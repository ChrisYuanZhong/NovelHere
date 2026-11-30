import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// A response whose bytes come in as the test says (the first decode window of a cut).
final class GrowingBytes: PieceByteSource {
    private let available = Mutex(0)

    func read(at offset: Int, maxLength: Int) async throws -> Data { Data() }

    func progress() async -> PieceByteProgress {
        PieceByteProgress(availableBytes: available.withLock { $0 }, hasEnded: false)
    }

    func grow(to count: Int) { available.withLock { $0 = count } }
}

/// The lazy cut (design-2 §1.4, C4): a speed commit or a voice edit while playing stops
/// nothing; the old audio already queued bridges until the new audio can be entered at a
/// unit boundary; a pause makes the next play start the paused sentence again (§1.6).
@MainActor @Suite struct RetuneCutTests {
    /// Sentence starts of the fixture pieces: 0.13 s, then every 2 s.
    static func start(_ entry: Int) -> TimeInterval { 0.13 + Double(entry) * 2 }

    static func samples(_ seconds: TimeInterval) -> Int { CanonicalAudio.sampleCount(forSeconds: seconds) }

    /// Plays the fixture chapter's stored pieces at 1x from item 0 at `seconds`.
    static func playing(
        paragraphs: [Int] = [3, 3], pieces: [Range<Int>] = [0..<3, 3..<6], atSeconds seconds: TimeInterval = 0.5,
        fingerprint: VoiceFingerprint = Fixture.voice
    ) async throws -> (Harness, [PieceRecord]) {
        let harness = Harness(chapters: [Fixture.chapter(0, paragraphs: paragraphs)])
        let chapter = await harness.chapter(0)
        let records = pieces.map { Fixture.piece(chapter, sentences: $0, fingerprint: fingerprint) }
        for record in records { harness.pieces.add(record) }
        harness.setAudio(Fixture.audio(chapter, stored: records, fingerprint: fingerprint))
        await harness.start(link: LinkStatus(
            activeConfigID: Fixture.configID, activeVoice: fingerprint, state: .healthy, outlook: .expected))
        _ = try await harness.openAndPlay()
        await harness.play(item: 0, atSeconds: seconds)
        return (harness, records)
    }

    /// The chapter's audio once the scheduler buys at 1.5x: `stored` of the new speed.
    static func fastAudio(_ harness: Harness, stored: [Range<Int>] = [], revision: UInt64) async -> (ChapterAudio, [PieceRecord]) {
        let chapter = await harness.chapter(0)
        let records = stored.map { Fixture.piece(chapter, sentences: $0, fingerprint: Fixture.fastVoice) }
        for record in records { harness.pieces.add(record) }
        return (Fixture.audio(chapter, stored: records, revision: revision, fingerprint: Fixture.fastVoice, listsVoice: true), records)
    }

    static func stopsOrTruncates(_ calls: [ScriptedRenderer.Call]) -> Bool {
        calls.contains { call in
            switch call {
            case .stop, .truncate: true
            default: false
            }
        }
    }

    // MARK: - The commit

    @Test func aCommitWhilePlayingTruncatesNothingAndAnchorsAtTheFirstUnitASecondAhead() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        let generation = harness.scheduler.lastDemand?.seekGeneration
        harness.renderer.clearCalls()

        await harness.coordinator.setRate(1.5)
        await harness.settle()

        #expect(!Self.stopsOrTruncates(harness.renderer.calls))
        #expect(!harness.renderer.calls.contains(.setRate(1.5)))
        #expect(harness.queue.count == 2)
        let demand = try #require(harness.scheduler.lastDemand)
        #expect(demand.rate == 1.5)
        #expect(demand.ramp == .retune(anchor: harness.sentence(0, 1), cutDone: false))
        #expect(demand.seekGeneration == generation)
        #expect(harness.coordinator.pendingRetune?.anchor == harness.sentence(0, 1))
        #expect(harness.playbackEvents.filter { $0 == .rateChanged }.count == 1)
        let stages = harness.startupStages.filter { $0.kind == .retune }
        #expect(stages.map(\.stage).prefix(2) == [.commandReceived, .retuneAnchored])
        // The anchor's lead: 2.13 s - 0.5 s.
        #expect(stages.first { $0.stage == .retuneAnchored }?.characters == 1_630)
        #expect(demand.trace?.id == stages.first?.trace)
        #expect(demand.trace?.kind == .retune)
    }

    @Test func aBoundaryLessThanASecondAheadIsPassedOverForTheAnchor() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 1.5)
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(harness.scheduler.lastDemand?.ramp == .retune(anchor: harness.sentence(0, 2), cutDone: false))
    }

    @Test func theLastUnitPlayingAnchorsAtTheSentenceAfterTheItem() async throws {
        let (harness, _) = try await Self.playing(atSeconds: Self.start(2) + 0.1)
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(harness.scheduler.lastDemand?.ramp == .retune(anchor: harness.sentence(0, 3), cutDone: false))
    }

    // MARK: - The bridge and the cut

    @Test func theOldQueueBridgesUntilTheNewAudioCanBeEnteredThenItCutsAtTheBoundary() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        let playing = harness.queue[0].id
        let bridged = harness.queue[1].id

        // The scheduler buys at the new speed and has nothing of it yet: the old items stay.
        await harness.publish(await Self.fastAudio(harness, revision: 2).0)
        #expect(harness.queue.map(\.id) == [playing, bridged])
        #expect(harness.coordinator.pendingRetune != nil)

        harness.renderer.clearCalls()
        let (audio, fast) = await Self.fastAudio(harness, stored: [1..<2], revision: 3)
        await harness.publish(audio)

        #expect(harness.renderer.calls.contains(.truncate(playing, Self.samples(Self.start(1)))))
        #expect(harness.renderer.calls.contains(.truncate(bridged, 0)))
        #expect(!harness.renderer.calls.contains(.stop))
        #expect(harness.queue.first?.id == playing)
        #expect(harness.queue.first?.cloudRun?.plan.sentences == [0])
        #expect(harness.queue.first?.cloudRun?.plan.endSample == Self.samples(Self.start(1)))
        #expect(harness.queue.dropFirst().first?.cloudRun?.pieceID == fast[0].id)
        #expect(harness.coordinator.pendingRetune == nil)
        #expect(harness.scheduler.lastDemand?.ramp == .retune(anchor: harness.sentence(0, 1), cutDone: true))
        #expect(harness.startupStages.last?.stage == .retuneCut)
        #expect(!harness.playbackEvents.contains(.waitingForNetwork))
    }

    @Test func aBoundaryInsideTheMarginIsNotCutAt() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        let playing = harness.queue[0].id
        // 0.13 s before the next boundary: too close for a cut there.
        harness.renderer.setPosition(RenderPosition(item: playing, sample: Self.samples(Self.start(1) - 0.13)))
        harness.renderer.clearCalls()
        await harness.publish(await Self.fastAudio(harness, stored: [1..<3], revision: 2).0)
        #expect(harness.renderer.calls.contains(.truncate(playing, Self.samples(Self.start(2)))))
        #expect(!harness.renderer.calls.contains(.truncate(playing, Self.samples(Self.start(1)))))
        #expect(harness.queue.first?.cloudRun?.plan.sentences == [0, 1])
    }

    /// The critique's slow path: no new audio for a while (an owed check, a grant less than
    /// 1 s ago, an old flight in the interactive slot: the scheduler's business). The old
    /// audio plays on through its boundaries, nothing waits, and the cut comes at the
    /// first boundary after the new audio's first decode window.
    @Test func theSlowPathPlaysTheOldAudioOnAndCutsAfterTheFirstDecodeWindow() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        let playing = harness.queue[0].id
        await harness.publish(await Self.fastAudio(harness, revision: 2).0)

        // The boundary into sentence 1 passes with nothing new.
        harness.renderer.setPosition(RenderPosition(item: playing, sample: Self.samples(Self.start(1) + 0.05)))
        await harness.advance(to: 100 + Self.start(1) - 0.5)
        #expect(harness.highlighted == harness.sentence(0, 1))
        #expect(harness.startupStages.contains { $0.stage == .retuneBoundaryMissed })

        // The new speed's piece for sentence 2 starts arriving: not entered before its first
        // decode window is in.
        let chapter = await harness.chapter(0)
        let bytes = GrowingBytes()
        bytes.grow(to: 1_000)
        let arriving = Fixture.arriving(chapter, sentences: 2..<3, fingerprint: Fixture.fastVoice, bytes: bytes)
        harness.renderer.clearCalls()
        await harness.publish(Fixture.audio(
            chapter, arriving: [arriving], revision: 3, fingerprint: Fixture.fastVoice, listsVoice: true))
        #expect(!Self.stopsOrTruncates(harness.renderer.calls))
        let recheck = try #require(harness.coordinator.retuneRecheckDeadline)

        bytes.grow(to: 5_000)
        await harness.advance(to: recheck)
        #expect(harness.renderer.calls.contains(.truncate(playing, Self.samples(Self.start(2)))))
        #expect(harness.queue.dropFirst().first?.cloudRun?.pieceID == arriving.pieceID)
        #expect(harness.coordinator.pendingRetune == nil)
        #expect(!harness.playbackEvents.contains(.waitingForNetwork))
        #expect(!harness.renderer.calls.contains(.stop))
    }

    @Test func withTheCloudUnavailableThereIsNoCutAndTheBridgePlaysThenTheOnDeviceVoice() async throws {
        let (harness, records) = try await Self.playing(paragraphs: [4, 4], pieces: [0..<3, 3..<6], atSeconds: 0.5)
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        let bridge = harness.queue.map(\.id)
        let chapter = await harness.chapter(0)
        await harness.publish(Fixture.audio(chapter, localOnly: [0..<8], revision: 2))
        await harness.setLink(LinkStatus(outlook: .unavailable(.noUsableConfig)))
        #expect(Array(harness.queue.prefix(2).map(\.id)) == bridge)
        #expect(harness.queue[1].cloudRun?.pieceID == records[1].id)
        #expect(!harness.renderer.calls.contains(.truncate(bridge[0], Self.samples(Self.start(1)))))
        // Past the bridge, the on-device voice at the new speed.
        #expect(harness.voices.rates.last == 1.5)
    }

    /// C4: nothing of the old settings plays past what was queued at the change.
    @Test func noOldAudioIsQueuedPastTheBridge() async throws {
        let (harness, records) = try await Self.playing(
            paragraphs: [4, 4], pieces: [0..<2, 2..<4, 4..<6, 6..<8], atSeconds: 0.5)
        #expect(harness.queue.count == 3)
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        await harness.publish(await Self.fastAudio(harness, revision: 2).0)
        await harness.finishAndStartNext()
        #expect(!harness.queue.contains { $0.cloudRun?.pieceID == records[3].id })
        #expect(harness.coordinator.pendingRetune != nil)
    }

    @Test func theAnchorMovesOnceWhenThePlayheadPassesTheLadder() async throws {
        let (harness, _) = try await Self.playing(paragraphs: [10, 10], pieces: [0..<10, 10..<20], atSeconds: 0.5)
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        let ladderEnd = try #require(harness.coordinator.pendingRetune?.ladderEnd)
        #expect(ladderEnd.sentenceIndex > 1)
        await harness.publish(await Self.fastAudio(harness, revision: 2).0)

        // The second item starts: the playhead (sentence 10) is past the ladder's text.
        await harness.finishAndStartNext()
        #expect(harness.coordinator.pendingRetune?.reanchored == true)
        #expect(harness.scheduler.lastDemand?.ramp == .retune(anchor: harness.sentence(0, 11), cutDone: false))
        #expect(harness.startupStages.filter { $0.stage == .retuneReanchored }.count == 1)

        // Further on, never again.
        let item = harness.queue[0].id
        harness.renderer.setPosition(RenderPosition(item: item, sample: Self.samples(Self.start(9) + 0.1)))
        await harness.advance(by: 30)
        #expect(harness.startupStages.filter { $0.stage == .retuneReanchored }.count == 1)
    }

    // MARK: - What ends a pending retune

    @Test func aSeekStopOrNewerCommitEndsThePendingRetune() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(harness.coordinator.pendingRetune != nil)

        // A newer commit computes its own anchor from the playhead.
        harness.renderer.setPosition(RenderPosition(item: harness.queue[0].id, sample: Self.samples(1.5)))
        await harness.coordinator.setRate(1.25)
        await harness.settle()
        #expect(harness.coordinator.pendingRetune?.kind == .speed(1.25))
        #expect(harness.coordinator.pendingRetune?.anchor == harness.sentence(0, 2))

        try await harness.coordinator.seek(SeekRequest(amount: 1, unit: .sentence, direction: .forward))
        await harness.settle()
        #expect(harness.coordinator.pendingRetune == nil)
        #expect(harness.scheduler.lastDemand?.ramp?.kind == .seek)

        await harness.coordinator.setRate(1.5)
        await harness.settle()
        await harness.coordinator.stop()
        await harness.settle()
        #expect(harness.coordinator.pendingRetune == nil)
        #expect(harness.scheduler.lastDemand?.ramp == nil)
    }

    @Test func aReleaseBackToTheSpeedPlayingNeedsNoCut() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        await harness.coordinator.setRate(1)
        await harness.settle()
        #expect(harness.coordinator.pendingRetune == nil)
        #expect(harness.scheduler.lastDemand?.ramp == nil)
    }

    @Test func aFixedSpeedVoiceNeedsNoCut() async throws {
        let fixed = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-Xiaoxiao:DragonLatestNeural", outputFormat: "mp3-24k")
        let (harness, _) = try await Self.playing(atSeconds: 0.5, fingerprint: fixed)
        #expect(harness.coordinator.snapshot.speedSupport == .fixed)
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(harness.coordinator.pendingRetune == nil)
        #expect(harness.coordinator.snapshot.rate == 1.5)
        #expect(harness.nowPlaying.infos.last?.rate == 1)
    }

    // MARK: - Paused, and the on-device voice

    @Test func aChangeWhilePausedStartsThePausedSentenceAgainAtTheNextPlay() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        await harness.coordinator.pause()
        await harness.settle()
        harness.renderer.clearCalls()
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(harness.coordinator.pendingRetune == nil)
        #expect(harness.coordinator.retuneOnPlay)
        #expect(!Self.stopsOrTruncates(harness.renderer.calls))

        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.renderer.calls.contains(.stop))
        #expect(harness.queue.first?.cloudRun?.plan.sentences.first == 0)
        #expect(harness.coordinator.playedSecondsInSentence == 0)
        #expect(harness.scheduler.lastDemand?.ramp == .retune(anchor: harness.sentence(0, 0), cutDone: true))
        #expect(!harness.coordinator.retuneOnPlay)
    }

    @Test func aChangeDuringAnInterruptionStartsTheSentenceAgainWhenItResumes() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        await harness.coordinator.handle(.interruptionBegan)
        await harness.settle()
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(harness.coordinator.retuneOnPlay)
        harness.renderer.clearCalls()
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(harness.renderer.calls.contains(.stop))
        #expect(harness.queue.first?.cloudRun?.plan.sentences.first == 0)
        #expect(harness.scheduler.lastDemand?.ramp == .retune(anchor: harness.sentence(0, 0), cutDone: true))
        #expect(!harness.coordinator.retuneOnPlay)
    }

    @Test func aLocalSentenceFinishesAtTheOldSpeedAndTheNextAreRenderedAtTheNew() async throws {
        let harness = Harness()
        await harness.start(link: LinkStatus(outlook: .unavailable(.noUsableConfig)))
        let chapter = await harness.chapter(0)
        harness.setAudio(Fixture.audio(chapter, localOnly: [0..<6]))
        #expect(try await harness.openAndPlay() == .onDeviceVoice)
        await harness.waitUntil { harness.queue.count >= 1 }
        await harness.settle()
        await harness.play(item: 0, atSeconds: 0.2)
        await harness.settle()
        let playing = harness.queue[0].id
        #expect(harness.voices.rates.allSatisfy { $0 == 1 })
        harness.renderer.clearCalls()

        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(harness.queue.first?.id == playing)
        #expect(!harness.renderer.calls.contains(.truncate(playing, 0)))
        #expect(harness.voices.rates.last == 1.5)
        #expect(harness.scheduler.lastDemand?.ramp == .retune(anchor: harness.sentence(0, 1), cutDone: true))
        #expect(harness.queue.dropFirst().allSatisfy { item in
            if case .local(let local) = item.content { return local.rate == 1.5 }
            return true
        })
    }

    // MARK: - Voice edits (design-2 §8.3)

    @Test func anEditOfThePlayingVoiceRetunesAndCarriesTheRevision() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        await harness.coordinator.retune(.voiceEdit(configID: Fixture.configID, revision: 3))
        await harness.settle()
        #expect(harness.coordinator.pendingRetune?.kind == .voice(configID: Fixture.configID))
        #expect(harness.scheduler.lastDemand?.configRevision == 3)
        #expect(harness.scheduler.lastDemand?.ramp == .retune(anchor: harness.sentence(0, 1), cutDone: false))

        // The edited voice's new audio: a new fingerprint of the same config.
        let edited = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-OtherNeural", outputFormat: "mp3-24k")
        let chapter = await harness.chapter(0)
        let record = Fixture.piece(chapter, sentences: 1..<3, fingerprint: edited)
        harness.pieces.add(record)
        await harness.publish(Fixture.audio(chapter, stored: [record], revision: 2, fingerprint: edited))
        #expect(harness.coordinator.pendingRetune == nil)
        #expect(harness.queue.dropFirst().first?.cloudRun?.pieceID == record.id)
    }

    @Test func anEditOfAnotherVoiceOnlyNotesTheRevision() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        await harness.coordinator.retune(.voiceEdit(configID: "config-2", revision: 1))
        await harness.settle()
        #expect(harness.coordinator.pendingRetune == nil)
        #expect(harness.scheduler.lastDemand?.configRevision == 1)
        #expect(harness.scheduler.lastDemand?.ramp?.kind == .start)
    }
}
