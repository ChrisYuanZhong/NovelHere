import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// design-3 §6.4, §6.5 through the real scheduler: when the download's voice can't go on
// (quota, a rejected key, a long 429 in the background under a task) the runner is told
// once (`needsVoice`), and the voice it pushes buys from the hole at the same speed; with no
// voice left the download waits on its voice's probe schedule. A plain `rateLimited` waits.
// The 429 evidence survives a relaunch. Quota exhaustion is never provoked live: these tests
// are the evidence for owner request R23.

@Suite struct DownloadFailoverTests {
    /// Answers every new request with `status` (a 429 with no `Retry-After` by default) and
    /// moves both clocks on, for `seconds`.
    static func answerAll(
        _ harness: SchedulerHarness, from first: inout Int, for seconds: TimeInterval, step: TimeInterval = 5,
        with events: [SynthesisEvent] = Responses.status(429)
    ) async {
        let end = harness.clock.now() + seconds
        while harness.clock.now() < end {
            while first < harness.requests.count {
                harness.provider.deliver(events, to: first)
                first += 1
            }
            await harness.settle()
            harness.dates.advance(by: step)
            await harness.advance(by: step)
        }
    }

    /// design-3 §12: 429s for 10+ minutes on F0 give `quotaSuspected`, then `needsVoice`
    /// with `.quota`. The runner pushes voice B (another key); B buys at the same speed from
    /// the hole and never what A stored.
    @Test func quotaSuspectedMovesTheDownloadToTheNextVoice() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let recorder = DownloadEventRecorder()
        await harness.start([Configs.a, Configs.b])
        await recorder.start(harness.scheduler)
        let end = try await harness.position(after: 40)
        let demand = harness.downloadDemand(voice: Configs.downloadVoice(Configs.a, speed: 1.25), end: end, speed: 1.25)
        await harness.setDownload(demand)
        var first = 0
        await Self.answerAll(harness, from: &first, for: 15 * 60)
        #expect(recorder.needsVoice.first.map { $0.configID == "a" && $0.reason == .quota } == true, "\(recorder.events)")
        #expect(recorder.needsVoice.count == 1)
        #expect(recorder.lastWait == .quota)

        let sentByA = harness.requests.count
        let moved = Configs.downloadVoice(Configs.b, speed: 1.25, reason: .quota)
        await harness.setDownload(harness.downloadDemand(
            voice: moved, end: end, speed: 1.25, fingerprints: [demand.voice.fingerprint]))
        var next = sentByA
        await harness.answerDownloads(from: &next, until: harness.clock.now() + 900)
        let byB = harness.requests.dropFirst(sentByA)
        #expect(!byB.isEmpty)
        #expect(byB.allSatisfy { $0.request.config.fingerprint == moved.fingerprint && $0.request.config.serverRate == "1.25" })
        #expect(harness.piecesByRequest[sentByA]?.range.lowerBound == 0)
        #expect(try await DownloadSchedulingTests.stored(harness, through: 40, fingerprint: moved.fingerprint))
        #expect(recorder.coveredCount == 1)
    }

    /// design-3 §6.5: no voice left, the download waits on the probe schedule of its voice
    /// ("the quota may be used up"); the first 200 continues it.
    @Test func withNoVoiceLeftAProbeThatSucceedsContinuesIt() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let recorder = DownloadEventRecorder()
        await harness.start()
        await recorder.start(harness.scheduler)
        let demand = harness.downloadDemand(end: try await harness.position(after: 40))
        await harness.setDownload(demand)
        var first = 0
        await Self.answerAll(harness, from: &first, for: 15 * 60)
        #expect(recorder.lastWait == .quota)
        let sent = harness.requests.count
        // The probe schedule: nothing for a while, then one small probe.
        var probes = 0
        for _ in 0..<120 where harness.requests.count == sent {
            harness.dates.advance(by: 5)
            await harness.advance(by: 5)
        }
        probes = harness.requests.count - sent
        try #require(probes == 1)
        #expect(harness.requests[sent].request.text.count <= 120)
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 900)
        #expect(harness.requests.count > sent + 1)
        #expect(try await DownloadSchedulingTests.stored(harness, through: 40, fingerprint: demand.voice.fingerprint))
    }

    /// design-3 §6.5: a rejected key fails over too (owner question 18).
    @Test func aRejectedKeyFailsOver() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let recorder = DownloadEventRecorder()
        await harness.start([Configs.a, Configs.b])
        await recorder.start(harness.scheduler)
        await harness.setDownload(harness.downloadDemand(end: try await harness.position(after: 40)))
        var first = 0
        await Self.answerAll(harness, from: &first, for: 30, with: Responses.status(401))
        #expect(recorder.needsVoice.map(\.reason) == [.rejected])
        #expect(recorder.lastWait == .rejected)
    }

    /// design-3 §6.4: `rateLimited` alone waits ("The service is busy. Trying again at …"),
    /// in the foreground even for a long wait: no failover.
    @Test func aRateLimitInTheForegroundWaits() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let recorder = DownloadEventRecorder()
        await harness.start([Configs.a, Configs.b])
        await recorder.start(harness.scheduler)
        await harness.setDownload(harness.downloadDemand(end: try await harness.position(after: 40), taskAttached: true))
        var first = 0
        await Self.answerAll(harness, from: &first, for: 10, with: Responses.status(429, retryAfter: 30))
        #expect(recorder.needsVoice.isEmpty)
        #expect(recorder.lastWait == .rateLimited)
        let wake = recorder.events.compactMap { if case .waiting(_, .rateLimited, let at) = $0 { at } else { nil } }.last
        #expect(wake != nil)
    }

    /// Owner question 6: in the background under a task with nothing playing, a 429 whose
    /// wait ends after the 20 s soft limit asks for a voice with another key (`.busy`), once
    /// per wait.
    @Test func aLongRateLimitInTheBackgroundAsksForABusyFailover() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let recorder = DownloadEventRecorder()
        await harness.start([Configs.a, Configs.b])
        await recorder.start(harness.scheduler)
        await harness.setDownload(harness.downloadDemand(
            end: try await harness.position(after: 40), taskAttached: true, inBackground: true))
        var first = 0
        await Self.answerAll(harness, from: &first, for: 10, with: Responses.status(429, retryAfter: 30))
        #expect(recorder.needsVoice.map(\.reason) == [.busy])
        #expect(recorder.needsVoice.first?.configID == "a")

        // A short wait does not.
        let short = try SchedulerHarness()
        defer { short.removeFiles() }
        let shortRecorder = DownloadEventRecorder()
        await short.start([Configs.a, Configs.b])
        await shortRecorder.start(short.scheduler)
        await short.setDownload(short.downloadDemand(
            end: try await short.position(after: 40), taskAttached: true, inBackground: true))
        var shortFirst = 0
        await Self.answerAll(short, from: &shortFirst, for: 2, step: 1, with: Responses.status(429, retryAfter: 2))
        #expect(shortRecorder.needsVoice.isEmpty)
    }

    /// design-3 §6.4: the 429 evidence is saved on every 429 and survives a relaunch: three
    /// 429 probes, a relaunch, then a fourth 10+ minutes after the first give
    /// `quotaSuspected` and the failover in the next run.
    @Test func the429EvidenceSurvivesARelaunch() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([Configs.a, Configs.b])
        let end = try await harness.position(after: 40)
        await harness.setDownload(harness.downloadDemand(end: end))
        var first = 0
        // Three 429 answers (the first request and two probes).
        while first < 3 {
            await Self.answerAll(harness, from: &first, for: 5)
        }
        let saved = try #require(try harness.database.linkMemory.loadLinkMemory())
        #expect(saved.configs.contains { $0.configID == "a" })
        await harness.setDownload(nil)

        // The app is killed; it comes back a minute later.
        harness.dates.advance(by: 60)
        await harness.advance(by: 60)
        let relaunched = try SchedulerHarness(sharing: harness)
        let recorder = DownloadEventRecorder()
        await relaunched.start([Configs.a, Configs.b])
        await recorder.start(relaunched.scheduler)
        let state = await relaunched.scheduler.gate.health(for: "a")?.state
        guard case .rateLimited(_, let consecutive)? = state else {
            Issue.record("restored state \(String(describing: state))")
            return
        }
        #expect(consecutive == 3)
        await relaunched.setDownload(relaunched.downloadDemand(end: end))
        var next = 0
        await Self.answerAll(relaunched, from: &next, for: 15 * 60)
        #expect(recorder.needsVoice.first?.reason == .quota)
        #expect(await relaunched.scheduler.gate.health(for: "a")?.state == .quotaSuspected)
        #expect(next >= 1)
    }

    /// The runner's choice after `needsVoice` (`DownloadFailover.candidates`, design-3 §6.5):
    /// the same key, a Fixed Speed voice at 1.25x, a voice already tried and an en-US voice
    /// for a zh book are passed over; a Multilingual voice is kept.
    @Test func theNextVoiceSkipsTheSameKeyFixedSpeedAndOtherLanguages() {
        let configs = [
            DownloadFailover.Candidate(configID: "a", keyFingerprint: "fp-a", voiceName: "zh-CN-XiaoxiaoNeural"),
            DownloadFailover.Candidate(configID: "a2", keyFingerprint: "fp-a", voiceName: "zh-CN-YunyangNeural"),
            DownloadFailover.Candidate(
                configID: "dragon", keyFingerprint: "fp-c", voiceName: "zh-CN-Xiaoxiao:DragonHDLatestNeural",
                isFixedSpeed: true),
            DownloadFailover.Candidate(configID: "en", keyFingerprint: "fp-d", voiceName: "en-US-AvaNeural"),
            DownloadFailover.Candidate(configID: "multi", keyFingerprint: "fp-e", voiceName: "en-US-AvaMultilingualNeural"),
            DownloadFailover.Candidate(configID: "b", keyFingerprint: "fp-b", voiceName: "zh-CN-YunxiNeural"),
        ]
        let next = DownloadFailover.candidates(
            configs, jobSpeed: 1.25, failedKeys: ["fp-a"], tried: ["a"], bookLanguage: "zh-Hans")
        #expect(next.map(\.configID) == ["multi", "b"])
    }

    /// A move to another voice scans the download from its start again: what the old voice
    /// gave nothing usable for (a piece error twice) was settled for that voice only, so the new
    /// one buys it, though the scan and the runner's cursor had passed it, and buys nothing
    /// else. Also when the moved download runs again after a relaunch, its new voice having
    /// stored nothing yet (audit scheduler-1).
    @Test(arguments: [false, true])
    func aMoveToAnotherVoiceBuysWhatTheOldOneCouldNotMake(afterARelaunch: Bool) async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let recorder = DownloadEventRecorder()
        var a = Configs.a
        a.hasSucceededBefore = true
        await harness.start([a, Configs.b])
        await recorder.start(harness.scheduler)
        let end = try await harness.position(after: 5, chapter: 1)
        let demand = harness.downloadDemand(end: end)
        await harness.setDownload(demand)
        var first = 0
        // Voice A answers its first piece twice with a status it does not document: its
        // sentences are not asked of A again in this process.
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 900) { index, request in
            harness.piecesByRequest[index].map { $0.chapter == 0 && $0.range.lowerBound == 0 } == true
                ? Responses.status(404)
                : Responses.whole(SchedulerHarness.audio(for: request), chunks: 3)
        }
        let silent = try #require(harness.piecesByRequest[0])
        try #require(silent.chapter == 0 && silent.range.lowerBound == 0)
        try #require(recorder.coveredCount == 1)

        // The runner moves the download to voice B, the cursor where voice A left it.
        if afterARelaunch { await harness.setDownload(nil) }
        let sentByA = harness.requests.count
        let moved = Configs.downloadVoice(Configs.b, from: end, reason: .quota)
        await harness.setDownload(harness.downloadDemand(
            voice: moved, end: end, cursor: end, fingerprints: [demand.voice.fingerprint]))
        var next = sentByA
        await harness.answerDownloads(from: &next, until: harness.clock.now() + 900)
        let byB = harness.requests.indices.dropFirst(sentByA).compactMap { harness.piecesByRequest[$0] }
        #expect(!byB.isEmpty)
        #expect(byB.allSatisfy {
            $0.chapter == 0 && $0.range.lowerBound >= silent.range.lowerBound && $0.range.upperBound <= silent.range.upperBound
        }, "\(byB)")
        #expect(try await DownloadSchedulingTests.stored(
            harness, through: silent.range.upperBound - 1, fingerprint: moved.fingerprint))
        #expect(recorder.coveredCount == 2)
    }

    /// A download whose range is stored already is covered at once, also on a voice that
    /// can't go on (its key rejected): it asks for no other voice (audit scheduler-7).
    @Test func aStoredRangeAsksForNoOtherVoice() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let recorder = DownloadEventRecorder()
        await harness.start([Configs.a, Configs.b])
        await recorder.start(harness.scheduler)
        let stored = try await harness.position(after: 10)
        await harness.setDownload(harness.downloadDemand(end: stored))
        var first = 0
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 900)
        try #require(recorder.coveredCount == 1)
        // Voice A's key is rejected on the next download's text.
        await harness.setDownload(harness.downloadDemand(
            id: DownloadID(rawValue: "download-2"), start: stored, end: try await harness.position(after: 40)))
        await Self.answerAll(harness, from: &first, for: 30, with: Responses.status(401))
        try #require(recorder.needsVoice.map(\.reason) == [.rejected])

        // A download of what is stored, on voice A.
        await harness.setDownload(harness.downloadDemand(id: DownloadID(rawValue: "download-3"), end: stored))
        #expect(recorder.coveredCount == 2)
        #expect(recorder.needsVoice.count == 1, "\(recorder.events)")
    }

    #if DEBUG
    /// `-NHInjectDownloadFault 429:<n>`: the next n download requests settle as a 429
    /// without reaching the provider.
    @Test func injectedFaultsSettleAsRateLimitsWithoutSending() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        var settings = SchedulerSettings()
        settings.injectedDownloadFaults = 1
        await harness.start([Configs.a], settings: settings)
        await harness.setDownload(harness.downloadDemand(end: try await harness.position(after: 40)))
        #expect(harness.requests.isEmpty)
        #expect(harness.requestDiagnostics().map(\.outcome).count == 1)
        guard case .rateLimited? = await harness.scheduler.gate.health(for: "a")?.state else {
            Issue.record("not rate-limited")
            return
        }
        // The faults are used up: the next request (a probe after the wait) is sent.
        for _ in 0..<40 where harness.requests.isEmpty { await harness.advance(by: 5) }
        #expect(harness.requests.count == 1)
    }
    #endif
}
