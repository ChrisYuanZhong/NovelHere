import AudioCodec
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSControl
import TTSPlanning
@testable import ListeningCoordinator

/// Decision 83's hand-back rule in continuous listening (kept by decision 85, for arriving
/// pieces too), and the owner's rule behind it:
/// "the user should never miss a sentence due to network errors. then, if an error
/// happened, we shouldn't let the user hear the same sentence twice."
///
/// - After the on-device voice, or after the wait of a hand-off, audio comes back only at a
///   piece's first sentence or a pause the aligner detected, also when a title pause or the
///   wait itself lies between (`AssemblyCursor.lastSource`).
/// - Stored audio that may not begin at the next sentence never makes playback wait: the
///   on-device voice says that sentence at once.
/// - A pause during a wait does not say the sentence heard last again.
@MainActor @Suite struct HandBackRuleTests {
    /// Plays what is queued item after item, as long as something is queued: what each item
    /// says, in order, with whether the on-device voice said it (title pauses left out).
    static func listenThrough(_ harness: Harness, limit: Int = 40) async -> [(sentences: [Int], isLocal: Bool)] {
        var heard: [(sentences: [Int], isLocal: Bool)] = []
        var seen: Set<RenderItemID> = []
        while let first = harness.queue.first, seen.count < limit {
            if !first.hasStarted { await harness.play(item: 0) }
            if seen.insert(first.id).inserted, !first.isTitlePause {
                heard.append((first.sentences.map(\.sentenceIndex), first.isLocal))
            }
            await harness.finishAndStartNext()
        }
        return heard
    }

    // MARK: - After the on-device voice and a title pause

    /// The on-device voice says the chapter title after a hand-off; its title pause is
    /// queued; then cloud audio of the title and the body arrives in one piece. The cloud
    /// voice neither says the title again (backing up to its unit's start) nor comes in at
    /// an estimate: the on-device voice reads on to the first detected pause.
    @Test(arguments: [[1, 0, 0, 1, 0], [1, 0, 1, 1, 0]] as [[Double]])
    func afterAnOnDeviceTitleAndItsPauseTheCloudVoiceComesBackOnlyAtADetectedPause(confidences: [Double]) async throws {
        // The on-device voice at once from the play on (decision 84: the play's own wait).
        let harness = Harness(
            chapters: [Fixture.chapter(0, title: true, paragraphs: [3, 3])],
            preferences: ListeningPreferences(localVoiceGrace: .immediately, playStartGrace: .immediately))
        harness.voices.hold(true)
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID)
        _ = try await harness.coordinator.play()
        await harness.waitUntil { harness.voices.heldCount == 1 }
        harness.voices.release()
        // The title is queued with its pause behind it; sentence 1's render is held.
        await harness.waitUntil { harness.voices.heldCount == 1 && harness.queue.count == 2 }
        await harness.settleGate()
        #expect(harness.queue.map(\.isLocal) == [true, false])
        #expect(harness.queue.last?.isTitlePause == true)
        let title = try #require(harness.queue.first)
        harness.renderer.setPosition(RenderPosition(item: title.id, sample: 0))
        await harness.coordinator.handleRendererEvent(.started(title.id))
        await harness.settleGate()

        let chapter = await harness.chapter(0)
        let piece = Fixture.piece(chapter, sentences: 0..<5, confidences: confidences)
        let rest = Fixture.piece(chapter, sentences: 5..<7)
        harness.pieces.add(piece)
        harness.pieces.add(rest)
        let audio = Fixture.audio(chapter, stored: [piece, rest], revision: 2)
        harness.setAudio(audio)
        await harness.coordinator.handleSchedulerEvent(.audio(audio))
        await harness.settleGate()
        let layout = PieceLayout(stored: piece.piece, configID: Fixture.configID)
        #expect(!harness.queue.contains { $0.cloudRun != nil }, "\(harness.queue.compactMap(\.cloudRun?.plan.sentences))")

        harness.voices.hold(false)
        harness.voices.release()
        await harness.settle()
        let heard = await Self.listenThrough(harness)
        #expect(heard.flatMap(\.sentences) == Array(0..<7), "\(heard)")
        for item in harness.coordinator.queue.compactMap(\.cloudRun) where item.pieceID == piece.id {
            #expect(layout.detectedEntryPoints[item.plan.firstEntry])
        }
        // The on-device voice reads up to the first detected pause after the title.
        let firstDetected = try #require((1..<5).first { layout.detectedEntryPoints[$0] })
        #expect(heard.filter(\.isLocal).flatMap(\.sentences) == Array(0..<firstDetected), "\(heard)")
    }

    /// Decision 85: a piece still arriving is entered after the on-device voice by the same
    /// rule, at its first sentence or at a pause detected in the audio that has arrived (a
    /// confirmed offset), never at an estimate of audio not yet there.
    @Test func anArrivingPieceAfterTheOnDeviceVoiceIsEnteredOnlyAtAPauseDetectedInWhatArrived() async throws {
        let harness = Harness(
            chapters: [Fixture.chapter(0, paragraphs: [4, 4])], preferences: ListeningPreferences(localVoiceGrace: .immediately))
        await harness.store(chapter: 0, [0..<2])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.deliver(.finished(harness.queue[0].id))
        let chapter = await harness.chapter(0)
        await harness.play(item: 0)
        #expect(harness.queue.first?.isLocal == true)
        #expect(harness.queue.first?.sentences == [harness.sentence(0, 2)])
        // Sentences 2-7 arriving; what arrived confirms the pause before sentence 5 only.
        let offsets = zip([0.13, 2.13, 4.13, 6.13, 8.13, 10.13], [1.0, 0, 0, 0.9, 0, 0]).map {
            StoredPiece.SentenceOffset(time: $0, confidence: $1)
        }
        let arriving = Fixture.arriving(chapter, sentences: 2..<8, offsets: offsets)
        await harness.publish(Fixture.audio(
            chapter, stored: [Fixture.piece(chapter, sentences: 0..<2)], arriving: [arriving], revision: 2))
        var spokenOnDevice: [Int] = []
        while let first = harness.queue.first, first.isLocal, spokenOnDevice.count < 8 {
            spokenOnDevice += first.sentences.map(\.sentenceIndex)
            await harness.finishAndStartNext()
        }
        #expect(spokenOnDevice == [2, 3, 4])
        let run = try #require(harness.queue.first?.cloudRun)
        #expect(run.pieceID == arriving.pieceID)
        #expect(run.plan.sentences == [5, 6, 7])
        #expect(run.plan.firstEntry == 3)
        #expect(run.plan.startSample == CanonicalAudio.sampleCount(forSeconds: 6.13))
        #expect(run.plan.fadeInSamples == CanonicalAudio.sampleCount(forSeconds: JoinPolicy.entryFadeInSeconds))
    }

    // MARK: - The first item after a hand-off

    /// Sentences 0-1 were heard in the cloud voice; sentence 2 never arrives; a download in
    /// another voice covers the whole chapter in one piece. After the grace the download
    /// takes over: not at the start of the unit sentence 2 is in (sentence 1 again), not at
    /// a promoted estimate, but where its piece has a detected pause; the on-device voice
    /// says what comes before.
    @Test(arguments: [[1, 1, 0.2, 1, 1, 1], [1, 1, 0.2, 0.2, 1, 1]] as [[Double]])
    func theFirstItemAfterAHandOffBeginsOnlyAtAPieceStartOrADetectedPause(confidences: [Double]) async throws {
        let harness = try await HandOffTests.runOut()
        let chapter = await harness.chapter(0)
        let piece = Fixture.piece(chapter, sentences: 0..<6, confidences: confidences, fingerprint: Fixture.downloadVoice)
        harness.pieces.add(piece)
        await harness.publish(Fixture.audio(
            chapter, stored: [Fixture.piece(chapter, sentences: 0..<2)], revision: 2,
            fallbacks: [Fixture.download(chapter, pieces: [piece])]))
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        await harness.advance(to: 104)
        let layout = PieceLayout(stored: piece.piece, configID: Fixture.downloadConfigID)
        let heard = await Self.listenThrough(harness)
        #expect(heard.flatMap(\.sentences) == Array(2..<6), "\(heard)")
        let firstDetected = try #require((2..<6).first { layout.detectedEntryPoints[$0] })
        #expect(heard.filter(\.isLocal).flatMap(\.sentences) == Array(2..<firstDetected), "\(heard)")
        #expect(heard.last?.isLocal == false)
    }

    // MARK: - Stored audio is never waited for

    /// A download played while the link was down; online again, the current voice's audio
    /// of sentences 3-5 arrives in one piece. Sentence 4 is the next: current audio comes
    /// in at an entry point (a promoted estimate included: no hand-off lay between). Where
    /// sentence 4 has none, the on-device voice says it at once, also with "never", where
    /// a wait would never end: the audio is stored.
    @Test(arguments: [[1, 0, 0], [1, 0, 1]] as [[Double]])
    func currentAudioThatCannotBeginAfterAFallbackIsNotWaitedFor(confidences: [Double]) async throws {
        let (harness, download) = try await PlayFirstPlaybackTests.playing(
            preferences: ListeningPreferences(localVoiceGrace: .never), downloadRanges: [2..<4])
        await harness.setLink(Fixture.offline)
        await harness.finishAndStartNext()
        #expect(harness.queue.first?.cloudRun?.pieceID == download[0].id)
        await harness.setLink(Fixture.healthy)
        let chapter = await harness.chapter(0)
        let back = Fixture.piece(chapter, sentences: 3..<6, confidences: confidences)
        harness.pieces.add(back)
        await harness.publish(Fixture.audio(
            chapter, stored: [Fixture.piece(chapter, sentences: 0..<2), back], revision: 2,
            fallbacks: [Fixture.download(chapter, pieces: download)]))
        let heard = await Self.listenThrough(harness)
        #expect(heard.flatMap(\.sentences) == Array(2..<6), "\(heard)")
        #expect(harness.coordinator.snapshot.state != .waitingForNetwork)
        #expect(!harness.playbackEvents.contains(.waitingForNetwork))
        let layout = PieceLayout(stored: back.piece, configID: Fixture.configID)
        let local = heard.filter(\.isLocal).flatMap(\.sentences)
        #expect(local == (layout.entryPoints[1] ? [] : [4]), "\(heard)")
    }

    /// Downloads first: the current voice plays sentences 0-2, and a download of the
    /// chapter in one piece arrives meanwhile. It takes over at sentence 3 where the piece
    /// can be entered there (a promoted estimate: a join with no hand-off); where it cannot,
    /// the on-device voice says sentence 3 at once, also with "never": nothing is bought
    /// from the cloud for what the download covers, so a wait would never end.
    @Test(arguments: [[1, 1, 1, 0.2, 0.2, 1], [1, 1, 1, 0.2, 1, 1]] as [[Double]])
    func aDownloadRankedFirstThatCannotBeginAtTheNextSentenceIsNotWaitedFor(confidences: [Double]) async throws {
        let harness = Harness(preferences: ListeningPreferences(
            localVoiceGrace: .never, playFirstOrder: PlayFirstOrder([.downloads, .current, .buffer])))
        let chapter = await harness.chapter(0)
        let current = Fixture.piece(chapter, sentences: 0..<3)
        harness.pieces.add(current)
        harness.setAudio(Fixture.audio(chapter, stored: [current]))
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        let piece = Fixture.piece(chapter, sentences: 0..<6, confidences: confidences, fingerprint: Fixture.downloadVoice)
        harness.pieces.add(piece)
        await harness.publish(Fixture.audio(
            chapter, stored: [current], revision: 2, fallbacks: [Fixture.download(chapter, pieces: [piece])]))
        let heard = await Self.listenThrough(harness)
        #expect(heard.flatMap(\.sentences) == Array(0..<6), "\(heard)")
        #expect(!harness.playbackEvents.contains(.waitingForNetwork))
        let layout = PieceLayout(stored: piece.piece, configID: Fixture.downloadConfigID)
        #expect(heard.filter(\.isLocal).flatMap(\.sentences) == (layout.entryPoints[3] ? [] : [3]), "\(heard)")
    }

    // MARK: - A pause during a wait

    /// Sentence 1 was heard to its end and playback waits for sentence 2. A pause and a
    /// resume (also after the keep-ready window let the audio go) go on at sentence 2:
    /// sentence 1 is not said again.
    @Test(arguments: [false, true])
    func aPauseWhileWaitingDoesNotSayTheLastSentenceAgain(pastTheKeepReadyWindow: Bool) async throws {
        let harness = Harness()
        let records = await harness.store(chapter: 0, [0..<2])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        let item = harness.queue[0].id
        // The renderer reaches sentence 1 (2.13 s into the piece) and the item ends.
        harness.renderer.setPosition(RenderPosition(item: item, sample: CanonicalAudio.sampleCount(forSeconds: 2.2)))
        await harness.advance(to: 102.2)
        #expect(harness.highlighted == harness.sentence(0, 1))
        await harness.deliver(.finished(item))
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)

        await harness.coordinator.pause()
        await harness.settle()
        if pastTheKeepReadyWindow { await harness.advance(by: 600) }
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.queue.isEmpty, "\(harness.queue.map(\.sentences))")
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)

        let chapter = await harness.chapter(0)
        let more = Fixture.piece(chapter, sentences: 2..<6)
        harness.pieces.add(more)
        await harness.publish(Fixture.audio(chapter, stored: records + [more], revision: 2))
        #expect(harness.queue.first?.sentences.first == harness.sentence(0, 2))
    }

    /// A pause in the middle of an item that the keep-ready window then lets go: the resume
    /// says the sentence it was in again from its start (it was cut off).
    @Test func aResumeAfterTheAudioWasLetGoSaysTheCutOffSentenceAgain() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<4])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        let item = harness.queue[0].id
        harness.renderer.setPosition(RenderPosition(item: item, sample: CanonicalAudio.sampleCount(forSeconds: 3)))
        await harness.advance(to: 102.2)
        #expect(harness.highlighted == harness.sentence(0, 1))
        await harness.coordinator.pause()
        await harness.settle()
        await harness.advance(by: 600)
        #expect(harness.queue.isEmpty)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.queue.first?.sentences.first == harness.sentence(0, 1))
    }
}
