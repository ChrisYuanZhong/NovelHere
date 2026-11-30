import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// The scheduler's side of Play First (owner, FINAL v4; design-3 §7.3 as adapted by C2):
// `ChapterAudio.fallbacks` from what downloads hold, the text a download covers left
// unbought under Downloads, and what `LinkStatus` tells the coordinator for "the cloud can
// play" (a failed check in `degraded`, a rate-limit wait against the buffer, the path).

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
        try #require(audio.fallbacks.count == 1)
        let fallback = audio.fallbacks[0]
        #expect(fallback.downloadID == source.id)
        #expect(fallback.voiceName == "zh-CN-XiaoxiaoNeural")
        #expect(fallback.speed == 1.25)
        #expect(fallback.madeAt == Self.madeAt)
        #expect(fallback.configID == "a")
        #expect((0...40).allSatisfy { audio.sentences[$0].isSkipped || fallback.coverage.isCovered($0) })
        #expect(!fallback.coverage.isCovered(60))
        // The download is what plays when the cloud can't, and first under Downloads.
        guard case .download = audio.source(forSentence: 1, playFirst: .downloads, cloudCanPlay: true, previous: nil) else {
            Issue.record("Downloads first does not play the download")
            return
        }
        guard case .download = audio.source(forSentence: 1, playFirst: .current, cloudCanPlay: false, previous: nil) else {
            Issue.record("Current offline does not play the download")
            return
        }
        // No download in another chapter.
        let other = try #require(await harness.scheduler.chapterAudio(for: ChapterKey(bookID: TestBook.id, chapterIndex: 2)))
        #expect(other.fallbacks.isEmpty)
        // The download deleted (no holds, so no sources): no fallbacks.
        await harness.scheduler.setDownloadHolds([])
        let bare = try #require(await harness.scheduler.chapterAudio(for: ChapterKey(bookID: TestBook.id, chapterIndex: 0)))
        #expect(bare.fallbacks.isEmpty)
    }

    /// FINAL v4: under Downloads the planner buys nothing a download covers, online too; it
    /// buys after the download's range. Under Current it buys the current settings there.
    @Test func underDownloadsTheRangeADownloadCoversIsNotBought() async throws {
        for playFirst in [PlayFirst.downloads, .current] {
            let harness = try SchedulerHarness()
            defer { harness.removeFiles() }
            await harness.start(settings: SchedulerSettings(playFirst: playFirst))
            let source = try await Self.finishedDownload(harness)
            await harness.scheduler.setDownloadSources([source])
            let before = harness.requests.count
            var first = before
            await harness.listen(.playing, at: 0, stayed: 120)
            await harness.answerDownloads(from: &first, until: harness.clock.now() + 60, quiet: 10)
            let playback = harness.piecesByRequest.filter { $0.key >= before && $0.value.chapter == 0 }.map(\.value.range)
            try #require(!playback.isEmpty, "\(playFirst)")
            switch playFirst {
            case .downloads:
                #expect(playback.allSatisfy { $0.lowerBound > 40 }, "\(playback)")
            case .current:
                #expect(playback.contains { $0.contains(0) || $0.lowerBound == 0 }, "\(playback)")
            }
        }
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
}
