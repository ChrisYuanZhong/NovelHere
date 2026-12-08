import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSControl
import TTSPlanning
@testable import ListeningCoordinator

/// Play First in playback (owner, FINAL v4; design-3 §7.3 as C2-C6 adapt it): which audio
/// plays when a download covers the text, the grace before a download, no second wait, the
/// return to current audio at a covered boundary, and what the scheduler and the screens
/// hear meanwhile.
@MainActor @Suite struct PlayFirstPlaybackTests {
    static let label = FallbackAudioLabel(downloadID: Fixture.downloadID, voiceName: "Xiaoxiao", speed: 1.2)

    /// Sentences 0-1 stored for the current voice; a download in another voice at 1.2x
    /// covers `downloadRanges`; playing sentence 0.
    static func playing(
        preferences: ListeningPreferences = ListeningPreferences(), paragraphs: [Int] = [3, 3],
        downloadRanges: [Range<Int>] = [2..<4, 4..<6], link: LinkStatus = Fixture.healthy
    ) async throws -> (harness: Harness, download: [PieceRecord]) {
        let harness = Harness(chapters: [Fixture.chapter(0, paragraphs: paragraphs)], preferences: preferences)
        let chapter = await harness.chapter(0)
        let current = Fixture.piece(chapter, sentences: 0..<2)
        harness.pieces.add(current)
        let download = await harness.storeDownload(chapter: 0, downloadRanges)
        harness.setAudio(Fixture.audio(chapter, stored: [current], fallbacks: [download.coverage]))
        await harness.start(link: link)
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        return (harness, download.records)
    }

    /// The link of the active config in `state`.
    static func link(
        _ state: LinkState, path: CloudPlayability.Path = .unproven, failedCheck: Bool = false, retry: TimeInterval? = nil,
        outlasts: Bool = false
    ) -> LinkStatus {
        LinkStatus(
            activeConfigID: Fixture.configID, activeVoice: Fixture.voice, state: state,
            configs: [ConfigLinkStatus(configID: Fixture.configID, state: state, retryInSeconds: retry)], outlook: .expected,
            path: path, failedCheckInDegraded: failedCheck, rateLimitOutlastsBuffer: outlasts)
    }

    // MARK: - Current

    @Test func currentWaitsForTheCloudThenPlaysTheDownloadBeforeTheOnDeviceVoice() async throws {
        let (harness, download) = try await Self.playing()
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.queue.isEmpty)
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.coordinator.graceDeadline == 104)
        await harness.advance(to: 104)
        // C6: after the grace the download covering the sentence plays, not the on-device voice.
        #expect(harness.queue.first?.cloudRun?.pieceID == download[0].id)
        #expect(harness.queue.dropFirst().first?.cloudRun?.pieceID == download[1].id)
        #expect(harness.voices.renders.isEmpty)
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.snapshot.source == .download(Self.label))
        // The config that made it is not in the roster: the voice is named by the piece.
        #expect(harness.coordinator.snapshot.voice == .cloud(configID: Fixture.downloadConfigID, voice: "zh-CN-XiaoxiaoNeural"))
        // A lower source, as the scheduler hears it: the hand-back piece is aimed ahead of it.
        guard case .localVoice(let playhead) = harness.scheduler.lastDemand?.activity else {
            Issue.record("the demand carries the download's playhead")
            return
        }
        #expect(playhead.sentence == harness.sentence(0, 2))
        #expect(playhead.remainingSeconds > 0)
        // Book time runs at the download's speed.
        #expect(harness.nowPlaying.infos.last?.rate == 1.2)
    }

    @Test func aSpeedChangeOnlineBuysAndPlaysTheNewSpeed() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        let current = [Fixture.piece(chapter, sentences: 0..<2), Fixture.piece(chapter, sentences: 2..<4)]
        for record in current { harness.pieces.add(record) }
        // A download of the settings before the change covers everything.
        let download = Fixture.download(chapter, pieces: current, fingerprint: Fixture.voice, voiceName: "Test", speed: 1)
        harness.setAudio(Fixture.audio(chapter, stored: current, fallbacks: [download]))
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0, atSeconds: 0.2)
        // The scheduler asks at the new speed (inside `update`) and has its audio: the
        // restart plays it, and the download of the old speed is not played.
        let fast = Fixture.piece(chapter, sentences: 0..<4, fingerprint: Fixture.fastVoice)
        harness.pieces.add(fast)
        harness.setAudio(Fixture.audio(
            chapter, stored: [fast], revision: 2, fingerprint: Fixture.fastVoice, fallbacks: [download]))
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(harness.scheduler.lastDemand?.speeds[Fixture.configID] == 1.5)
        #expect(harness.scheduler.lastDemand?.ramp?.isRetune == true)
        #expect(harness.queue.first?.cloudRun?.pieceID == fast.id)
        #expect(!harness.queue.contains { $0.cloudRun?.layout.isFallback == true })
    }

    @Test func offlineDropsToTheDownloadAtOnceAndTheReturnComesAtACoveredBoundary() async throws {
        let (harness, download) = try await Self.playing()
        await harness.setLink(Fixture.offline)
        // No grace and no gap: the download is queued behind what plays.
        #expect(harness.queue.count == 3)
        #expect(harness.queue[1].cloudRun?.pieceID == download[0].id)
        await harness.finishAndStartNext()
        #expect(!harness.playbackEvents.contains(.waitingForNetwork))
        #expect(harness.clock.now() == 100)
        #expect(harness.coordinator.snapshot.source == .download(Self.label))
        #expect(harness.queue[1].cloudRun?.pieceID == download[1].id)

        // Online again, and the current voice's audio of sentences 4-5 arrives: the queued
        // download item gives way at that boundary.
        await harness.setLink(Fixture.healthy)
        #expect(harness.queue[1].cloudRun?.pieceID == download[1].id)
        let chapter = await harness.chapter(0)
        let back = Fixture.piece(chapter, sentences: 4..<6)
        harness.pieces.add(back)
        let first = harness.queue[1].id
        await harness.publish(Fixture.audio(
            chapter, stored: [Fixture.piece(chapter, sentences: 0..<2), back], revision: 2,
            fallbacks: [Fixture.download(chapter, pieces: download)]))
        #expect(harness.renderer.calls.contains(.truncate(first, 0)))
        #expect(harness.queue[1].cloudRun?.pieceID == back.id)
        await harness.finishAndStartNext()
        #expect(harness.coordinator.snapshot.source == nil)
        #expect(harness.scheduler.lastDemand?.activity == .playing)
    }

    @Test func degradedWithAFailedCheckCountsAsUnableToPlay() async throws {
        // The check fails while playing (a Play has the link checked again, so one that
        // failed before it does not count: decision 84).
        let (failed, download) = try await Self.playing()
        await failed.setLink(Self.link(.degraded, failedCheck: true))
        await failed.deliver(.finished(failed.queue[0].id))
        #expect(failed.queue.first?.cloudRun?.pieceID == download[0].id)
        #expect(failed.coordinator.graceDeadline == nil)

        // Degraded with no failed check can still play: the usual wait first.
        let (waiting, _) = try await Self.playing(link: Self.link(.degraded))
        await waiting.deliver(.finished(waiting.queue[0].id))
        #expect(waiting.queue.isEmpty)
        #expect(waiting.coordinator.graceDeadline == 104)
    }

    @Test func aShortRateLimitWaitsAndALongOneDoesNot() async throws {
        let (short, download) = try await Self.playing(link: Self.link(.rateLimited, retry: 2, outlasts: false))
        await short.deliver(.finished(short.queue[0].id))
        #expect(short.queue.isEmpty)
        #expect(short.coordinator.snapshot.state == .waitingForNetwork)
        await short.advance(to: 104)
        #expect(short.queue.first?.cloudRun?.pieceID == download[0].id)

        let (long, longDownload) = try await Self.playing(link: Self.link(.rateLimited, retry: 90, outlasts: true))
        await long.deliver(.finished(long.queue[0].id))
        #expect(long.queue.first?.cloudRun?.pieceID == longDownload[0].id)
        #expect(long.coordinator.graceDeadline == nil)
    }

    @Test func aSatelliteOnlyPathCannotPlay() async throws {
        let (harness, download) = try await Self.playing(link: Self.link(.healthy, path: .satelliteOnly))
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.queue.first?.cloudRun?.pieceID == download[0].id)
        #expect(!harness.playbackEvents.contains(.waitingForNetwork))
    }

    @Test func aWeakSignalGivesAtMostOneWaitOverCoveredSentences() async throws {
        let (harness, _) = try await Self.playing(
            paragraphs: [10, 12], downloadRanges: (2..<22).map { $0..<($0 + 1) })
        await harness.deliver(.finished(harness.queue[0].id))
        await harness.advance(to: 104)
        #expect(harness.queue.first?.cloudRun?.layout.isFallback == true)
        await harness.play(item: 0)
        // The link flaps between able and unable to play over twenty covered sentences.
        for step in 0..<18 {
            await harness.setLink(step.isMultiple(of: 2) ? Self.link(.degraded, failedCheck: true) : Fixture.healthy)
            #expect(harness.queue.count >= 2, "step \(step)")
            await harness.finishAndStartNext()
            #expect(harness.coordinator.graceDeadline == nil, "step \(step)")
        }
        #expect(harness.playbackEvents.filter { $0 == .waitingForNetwork }.count == 1)
        #expect(harness.voices.renders.isEmpty)
    }

    @Test func theEndOfTheDownloadsRangeWaitsOnceMore() async throws {
        let (harness, _) = try await Self.playing(downloadRanges: [2..<4])
        await harness.deliver(.finished(harness.queue[0].id))
        await harness.advance(to: 104)
        await harness.play(item: 0)
        // Sentence 4 has nothing: the usual wait, once, then the on-device voice.
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.coordinator.graceDeadline == 108)
        await harness.advance(to: 108)
        #expect(harness.queue.first?.isLocal == true)
    }

    // MARK: - Downloads

    @Test func downloadsFirstPlaysTheDownloadOnlineWithNoWaitAndAsksNothingEarly() async throws {
        let harness = Harness(preferences: ListeningPreferences(playFirstOrder: PlayFirstOrder([.downloads, .current, .buffer])))
        let chapter = await harness.chapter(0)
        let current = [Fixture.piece(chapter, sentences: 0..<3), Fixture.piece(chapter, sentences: 3..<6)]
        for record in current { harness.pieces.add(record) }
        let download = await harness.storeDownload(chapter: 0, [0..<3, 3..<6])
        harness.setAudio(Fixture.audio(chapter, stored: current, fallbacks: [download.coverage]))
        await harness.start()
        #expect(try await harness.openAndPlay() == .cloudAudio)
        #expect(harness.queue.map { $0.cloudRun?.pieceID } == download.records.map(\.id))
        #expect(!harness.scheduler.demands.contains { $0.activity.isWaitingForNetwork })
        await harness.play(item: 0)
        // The first choice, not a lower source: the scheduler hears plain playing.
        #expect(harness.scheduler.lastDemand?.activity == .playing)
        #expect(harness.coordinator.snapshot.source == .download(Self.label))
        // A change: the notice is published once.
        await harness.coordinator.setRate(1.25)
        await harness.settle()
        #expect(harness.coordinator.snapshot.notice?.kind == .startsAfterDownload(.speed))
        #expect(harness.coordinator.lastNoticeID == 1)
        await harness.finishAndStartNext()
        await harness.advance(by: 6)
        #expect(harness.coordinator.snapshot.notice == nil)
        #expect(harness.coordinator.lastNoticeID == 1)
        // Its time ran out while the download still plays: the snapshot says so, which lets
        // the app hold it under VoiceOver; a stop ends it.
        #expect(harness.coordinator.snapshot.expiredNoticeID == 1)
        await harness.coordinator.stopListening(bookID: Fixture.bookID, readerPlace: nil, from: .fullPlayer)
        await harness.settle()
        #expect(harness.coordinator.snapshot.expiredNoticeID == nil)
    }

    @Test func changingPlayFirstChoosesWhatIsQueuedAgain() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        let current = [Fixture.piece(chapter, sentences: 0..<3), Fixture.piece(chapter, sentences: 3..<6)]
        for record in current { harness.pieces.add(record) }
        let download = await harness.storeDownload(chapter: 0, [0..<3, 3..<6])
        harness.setAudio(Fixture.audio(chapter, stored: current, fallbacks: [download.coverage]))
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        #expect(harness.queue[1].cloudRun?.pieceID == current[1].id)
        await harness.coordinator.apply(ListeningPreferences(playFirstOrder: PlayFirstOrder([.downloads, .current, .buffer])))
        await harness.settle()
        #expect(harness.queue[1].cloudRun?.pieceID == download.records[1].id)
        await harness.coordinator.apply(ListeningPreferences(playFirstOrder: .default))
        await harness.settle()
        #expect(harness.queue[1].cloudRun?.pieceID == current[1].id)
    }

    // MARK: - The pause-grace end (design-3 §5.2)

    @Test func keepAliveFollowsPlayPauseAndTheGraceEnd() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        #expect(harness.coordinator.keepAlive == .none)
        _ = try await harness.openAndPlay()
        #expect(harness.coordinator.keepAlive == .playing)
        await harness.coordinator.pause()
        await harness.settle()
        #expect(harness.coordinator.keepAlive == .pauseGrace)
        // A subscriber hears the current value first (the stream keeps the newest only).
        var during = harness.coordinator.keepAliveChanges().makeAsyncIterator()
        #expect(await during.next() == .pauseGrace)
        await harness.advance(by: 19.9)
        #expect(harness.coordinator.keepAlive == .pauseGrace)
        await harness.advance(by: 0.1)
        // The pause-grace end.
        #expect(harness.coordinator.keepAlive == .none)
        #expect(await during.next() == PlaybackKeepAlive.none)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(await during.next() == .playing)
        await harness.coordinator.stop()
        await harness.settle()
        #expect(await during.next() == PlaybackKeepAlive.none)
    }

    @Test func anExpiredGraceTaskEndsTheGraceToo() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.coordinator.pause()
        await harness.settle()
        harness.tasks.expireLast()
        await harness.waitUntil { harness.coordinator.keepAlive == .none }
        await harness.settle()
        #expect(harness.coordinator.keepAlive == .none)
    }
}
