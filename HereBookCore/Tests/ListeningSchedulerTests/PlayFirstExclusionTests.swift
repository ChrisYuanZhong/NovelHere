import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// The scheduler's side of Play First (requests-6 decision 51; design-3 §7.3 as adapted by
// C2): `ChapterAudio.fallbacks` from what downloads hold and from the Short-term Buffer
// (other voices and speeds no download holds), the text a source ranked above Current
// covers left unbought, a download of the current voice and speed played as Current with
// nothing bought, and what `LinkStatus` tells the coordinator for "the cloud can play" (a
// failed check in `degraded`, a rate-limit wait against the buffer, the path).

@Suite struct PlayFirstExclusionTests {
    static let madeAt = Date(timeIntervalSince1970: 1_800_000_000)

    /// A finished download of chapter 0 through sentence `last`, made at `speed`, and its
    /// source as the facade sends it.
    static func finishedDownload(
        _ harness: SchedulerHarness, speed: Double = 1.25, through last: Int = 40
    ) async throws -> DownloadSource {
        let voice = Configs.downloadVoice(Configs.a, speed: speed)
        let demand = harness.downloadDemand(voice: voice, end: try await harness.position(after: last), speed: speed)
        var first = harness.requests.count
        await harness.setDownload(demand)
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 900)
        await harness.setDownload(nil)
        try #require(try await DownloadSchedulingTests.stored(harness, through: last, fingerprint: voice.fingerprint))
        return DownloadSource(id: demand.id, hold: demand.hold, voices: [voice], madeAt: madeAt)
    }

    /// Fallbacks name the download, its voice and speed and when it was made, and cover
    /// only what its hold holds: audio of the same voice and speed past its range is not
    /// the download's.
    @Test func fallbacksAreWhatDownloadsHold() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let source = try await Self.finishedDownload(harness)
        // Playback at the download's speed past its range.
        var first = harness.requests.count
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 60, rate: 1.25)
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 20, quiet: 5)
        await harness.scheduler.setDownloadSources([source])
        await harness.listen(.paused, at: 0)
        let audio = try #require(await harness.scheduler.chapterAudio(for: ChapterKey(bookID: TestBook.id, chapterIndex: 0)))
        let downloads = audio.fallbacks.filter { $0.downloadID != nil }
        try #require(downloads.count == 1)
        let fallback = downloads[0]
        #expect(fallback.downloadID == source.id)
        #expect(fallback.voiceName == "zh-CN-XiaoxiaoNeural")
        #expect(fallback.speed == 1.25)
        #expect(fallback.madeAt == Self.madeAt)
        #expect(fallback.configID == "a")
        #expect((0...40).allSatisfy { audio.sentences[$0].isSkipped || fallback.coverage.isCovered($0) })
        #expect(!fallback.coverage.isCovered(60))
        // What playback stored at 1.25 past the download's range, which no hold holds, is
        // the Short-term Buffer (requests-6 decision 51): at 1× the current voice is
        // another fingerprint.
        let buffers = audio.fallbacks.filter { $0.origin == .buffer }
        try #require(buffers.count == 1)
        #expect(buffers[0].fingerprint == source.voices[0].fingerprint)
        #expect(buffers[0].speed == 1.25)
        #expect(buffers[0].coverage.isCovered(60))
        #expect((0...40).allSatisfy { !buffers[0].coverage.isCovered($0) }, "held pieces are the download's, not the buffer's")
        // The buffer names its voice as the config with that voice is named, as a download
        // does; the voice id only while the config has no name.
        #expect(buffers[0].voiceName == "zh-CN-XiaoxiaoNeural")
        var named = Configs.a
        named.name = "Xiaoxiao"
        await harness.scheduler.setConfigs([named])
        let renamed = try #require(await harness.scheduler.chapterAudio(for: ChapterKey(bookID: TestBook.id, chapterIndex: 0)))
        #expect(renamed.fallbacks.first { $0.origin == .buffer }?.voiceName == "Xiaoxiao")
        // The download is what plays when the cloud can't, and first under Downloads.
        let downloadsFirst = PlayFirstOrder([.downloads, .current, .buffer])
        guard case .fallback(let first) = audio.source(forSentence: 1, order: downloadsFirst, cloudCanPlay: true, previous: nil),
              first.source == .downloads else {
            Issue.record("Downloads first does not play the download")
            return
        }
        guard case .fallback(let offline) = audio.source(forSentence: 1, order: .default, cloudCanPlay: false, previous: nil),
              offline.source == .downloads else {
            Issue.record("Current offline does not play the download")
            return
        }
        // No download in another chapter.
        let other = try #require(await harness.scheduler.chapterAudio(for: ChapterKey(bookID: TestBook.id, chapterIndex: 2)))
        #expect(other.fallbacks.isEmpty)
        // The download deleted (no holds, so no sources): its audio is all Short-term Buffer.
        await harness.scheduler.setDownloadHolds([])
        let bare = try #require(await harness.scheduler.chapterAudio(for: ChapterKey(bookID: TestBook.id, chapterIndex: 0)))
        #expect(bare.fallbacks.allSatisfy { $0.origin == .buffer })
        #expect(bare.fallbacks.first?.coverage.isCovered(1) == true)
    }

    /// Downloads above Current: the planner buys nothing a download covers, online too; it
    /// buys after the download's range. Under the default order it buys the current
    /// settings there.
    @Test func underDownloadsTheRangeADownloadCoversIsNotBought() async throws {
        for downloadsFirst in [true, false] {
            let harness = try SchedulerHarness()
            defer { harness.removeFiles() }
            let order = downloadsFirst ? PlayFirstOrder([.downloads, .current, .buffer]) : .default
            await harness.start(settings: SchedulerSettings(playFirstOrder: order))
            let source = try await Self.finishedDownload(harness)
            await harness.scheduler.setDownloadSources([source])
            let before = harness.requests.count
            var first = before
            await harness.listen(.playing, at: 0, stayed: 120)
            await harness.answerDownloads(from: &first, until: harness.clock.now() + 60, quiet: 10)
            let playback = harness.piecesByRequest.filter { $0.key >= before && $0.value.chapter == 0 }.map(\.value.range)
            try #require(!playback.isEmpty, "\(order)")
            if downloadsFirst {
                #expect(playback.allSatisfy { $0.lowerBound > 40 }, "\(playback)")
            } else {
                #expect(playback.contains { $0.contains(0) || $0.lowerBound == 0 }, "\(playback)")
            }
        }
    }

    /// Decision 51's confirmation (c): with Current first (the default order), a download
    /// whose fingerprint is the current voice's at its speed is played as Current, and
    /// nothing is bought for its range.
    @Test func aDownloadOfTheCurrentVoiceAndSpeedIsPlayedAndNotBought() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let source = try await Self.finishedDownload(harness, speed: 1.25)
        await harness.scheduler.setDownloadSources([source])
        let before = harness.requests.count
        var first = before
        // Playback with `a` at its own speed, 1.25.
        await harness.listen(.playing, at: 0, stayed: 120, speeds: ["a": 1.25])
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 60, quiet: 10)
        let audio = try #require(await harness.scheduler.chapterAudio(for: ChapterKey(bookID: TestBook.id, chapterIndex: 0)))
        #expect(audio.voices.first?.fingerprint == source.voices[0].fingerprint)
        for index in [1, 20, 40] {
            if case .current(.stored) = audio.source(forSentence: index, order: .default, cloudCanPlay: true, previous: nil) {
            } else {
                Issue.record("sentence \(index) of the download does not play as Current")
            }
        }
        let playback = harness.piecesByRequest.filter { $0.key >= before && $0.value.chapter == 0 }.map(\.value.range)
        #expect(playback.allSatisfy { $0.lowerBound > 40 }, "nothing is bought at or before sentence 40: \(playback)")
        #expect(harness.requests.dropFirst(before).allSatisfy { $0.request.config.serverRate == "1.25" })
    }

    /// The Short-term Buffer ranked above Current: what it covers is played from it and
    /// not bought at the new speed; under the default order the new speed is bought there.
    @Test func bufferAboveCurrentIsNotBought() async throws {
        for bufferFirst in [true, false] {
            let harness = try SchedulerHarness()
            defer { harness.removeFiles() }
            let order = bufferFirst ? PlayFirstOrder([.buffer, .current, .downloads]) : .default
            await harness.start(settings: SchedulerSettings(playFirstOrder: order))
            // Playback at 1× stores the start of the chapter.
            var first = 0
            await harness.listen(.playing, at: 0, stayed: 30)
            let answered = await harness.answerDownloads(from: &first, until: harness.clock.now() + 30, quiet: 5)
            var stored: Set<Int> = []
            for index in answered where harness.piecesByRequest[index]?.chapter == 0 {
                stored.formUnion(harness.piecesByRequest[index]!.range)
            }
            try #require(stored.contains(0) && stored.contains(5))
            // The speed changes to 1.25 at sentence 0.
            let before = harness.requests.count
            first = before
            await harness.listen(.playing, at: 0, stayed: 30, rate: 1.25)
            await harness.answerDownloads(from: &first, until: harness.clock.now() + 30, quiet: 5)
            let audio = try #require(await harness.scheduler.chapterAudio(for: ChapterKey(bookID: TestBook.id, chapterIndex: 0)))
            #expect(audio.fallbacks.contains { $0.origin == .buffer && $0.coverage.isCovered(1) })
            var bought: Set<Int> = []
            for (index, piece) in harness.piecesByRequest where index >= before && piece.chapter == 0 {
                bought.formUnion(piece.range)
            }
            if bufferFirst {
                #expect(bought.isDisjoint(with: stored), "\(bought.sorted())")
                if case .fallback(let placement) = audio.source(forSentence: 1, order: order, cloudCanPlay: true, previous: nil) {
                    #expect(placement.source == .buffer)
                } else {
                    Issue.record("the buffer does not play first")
                }
            } else {
                #expect(bought.contains(0) || bought.contains(1), "\(bought.sorted())")
            }
        }
    }

    /// Stored audio removed outside the scheduler (the speed popover's clear question,
    /// Settings → Storage): what it read is forgotten and playback is told at once.
    @Test func storedAudioRemovedForgetsTheCoverage() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        var first = 0
        await harness.listen(.paused, at: 0)
        await harness.listen(.playing, at: 0, stayed: 30)
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 20, quiet: 5)
        await harness.listen(.paused, at: 0)
        let key = ChapterKey(bookID: TestBook.id, chapterIndex: 0)
        let before = try #require(await harness.scheduler.chapterAudio(for: key))
        let pieces = before.voices[0].coverage.pieces
        try #require(!pieces.isEmpty)
        _ = try await harness.store.remove(ids: pieces.map(\.id))
        await harness.scheduler.storedAudioRemoved(bookID: TestBook.id)
        await harness.settle()
        let after = try #require(await harness.scheduler.chapterAudio(for: key))
        #expect(after.voices[0].coverage.pieces.isEmpty)
        #expect(after.revision > before.revision)
    }

    /// `LinkStatus` for "the cloud can play" (design-3 §7.3): the path, a failed check in
    /// `degraded`, and a rate-limit wait longer than the stored audio.
    @Test func theLinkStatusSaysWhatTheCoordinatorNeeds() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        var link = await harness.link()
        #expect(link.path == .usable)
        #expect(!link.failedCheckInDegraded)
        #expect(link.cloudCanPlay())

        // A failed check: degraded after a failed check, so the cloud can't play.
        harness.probe.answer { _ in .timedOut }
        await harness.trigger(.retryTap)
        await harness.advance(by: 1)
        link = await harness.link()
        #expect(link.state == .degraded)
        #expect(link.failedCheckInDegraded)
        #expect(!link.cloudCanPlay())

        // The check passes again; a 429 with a 30 s wait and nothing stored ahead.
        harness.probe.answer { _ in .passed }
        await harness.trigger(.retryTap)
        await harness.advance(by: 1)
        link = await harness.link()
        #expect(!link.failedCheckInDegraded)
        try #require(!harness.requests.isEmpty)
        await harness.answer(harness.requests.count - 1, with: Responses.status(429, retryAfter: 30))
        link = await harness.link()
        #expect(link.state == .rateLimited)
        #expect(link.rateLimitOutlastsBuffer)
        #expect(!link.cloudCanPlay())

        // No path.
        await harness.report(.noPath)
        link = await harness.link()
        #expect(link.path == .offline)
        #expect(!link.cloudCanPlay())
    }

    /// A Play re-creates the path monitor, after which every host owes a check: a check that
    /// failed before the Play no longer says the cloud can't play; the Play's own check
    /// decides (decision 84: a Play with the link back is not sent to the on-device voice
    /// by a check from before it).
    @Test func aPlayForgetsACheckThatFailedBeforeIt() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        harness.probe.answer { _ in .timedOut }
        await harness.trigger(.retryTap)
        await harness.advance(by: 1)
        try #require(await harness.link().failedCheckInDegraded)
        await harness.listen(.paused, at: 0)
        await harness.advance(by: 30)
        try #require(await harness.link().failedCheckInDegraded)

        // At the Play, before its own check has run.
        let atPlay = await harness.scheduler.linkApplying(.playbackCommand(startsPlayback: true))
        #expect(atPlay.state == .degraded)
        #expect(!atPlay.failedCheckInDegraded)
        #expect(atPlay.cloudCanPlay())

        // Its own check fails too: the cloud can't play again.
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 1)
        let checked = await harness.link()
        #expect(checked.failedCheckInDegraded)
        #expect(!checked.cloudCanPlay())
    }
}

extension SynthesisScheduler {
    /// `trigger` without the pass after it: the link status right after the trigger is
    /// applied, before any check it starts can finish.
    fileprivate func linkApplying(_ trigger: SchedulerTrigger) -> LinkStatus {
        apply(trigger)
        return linkStatus()
    }
}
