import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import Testing
import TTSControl
@testable import ListeningScheduler

// PLAN 6.7 rules 1, 2 and 5 through the real scheduler, and PLAN 12's simulations of them.

@Suite struct NoPathTests {
    /// PLAN 12: "3 minutes with no path (zero requests of any kind)".
    @Test func withNoPathNothingIsSentCheckedOrTimed() async throws {
        let harness = try SchedulerHarness(path: .noPath)
        defer { harness.removeFiles() }
        await harness.start()
        let sim = ListeningSimulation(harness: harness)
        await harness.listen(sim.activity, at: 0)
        #expect(harness.clock.sleeperCount == 0)
        await sim.run(for: 180, step: 1)
        #expect(harness.requests.isEmpty)
        #expect(harness.checks.isEmpty)
        #expect(sim.mostTimersArmed == 0)
        #expect(await harness.link().configs.first?.state == .offline)
    }

    /// Rule 1's guard against a stale report: a play command forces one check, which iOS
    /// refuses with truly no path; then nothing, and no timer.
    @Test func aPlayCommandWithNoPathForcesAtMostOneCheck() async throws {
        let harness = try SchedulerHarness(path: .noPath)
        defer { harness.removeFiles() }
        harness.probe.answer { _ in .noPath }
        await harness.start()
        let sim = ListeningSimulation(harness: harness)
        await sim.press()
        await sim.run(for: 120, step: 1)
        #expect(harness.requests.isEmpty)
        // Exactly one: the monitor the command re-creates reports no path again, which
        // does not cancel the check the command forces.
        #expect(harness.checks.count == 1)
        #expect(sim.mostTimersArmed == 0)
        #expect(harness.monitor.monitorsCreated == 2)   // re-created by the play command
    }

    /// Rule 1's guard against a stale report, as playback hears it: the coordinator forgets
    /// its copy of the path on the first event after a suspension (owner, 2026-12-08, Q11),
    /// so the scheduler owes it a status once the new monitor reports, also when that report
    /// says "no path" again, as the one before the suspension did, and lands while a pass is
    /// still planning. Without it a lock-screen Play with truly no network would wait out
    /// the whole grace period.
    @Test func aResumeWithNoPathStillSendsTheOfflineStatus() async throws {
        let held = Mutex<HeldBookText?>(nil)
        let harness = try SchedulerHarness(path: .noPath, bookText: { text in
            let wrapped = HeldBookText(text)
            held.withLock { $0 = wrapped }
            return wrapped
        })
        defer { harness.removeFiles() }
        let text = try #require(held.withLock { $0 })
        await harness.start()
        #expect(await harness.link().path == .offline)
        let links = LinkRecorder(await harness.scheduler.events())
        // The stream starts with the latest status: the one from before the suspension.
        await links.wait(forCount: 1)

        // A pass waits in a chapter read while the app resumes and the new monitor reports.
        text.hold()
        let pass = Task {
            await harness.scheduler.update(ListeningDemand(
                bookID: TestBook.id, playhead: SentencePosition(chapterIndex: 0, sentenceIndex: 0),
                activity: .waitingForNetwork(since: harness.clock.now()), rate: 1, seekGeneration: 1))
        }
        for _ in 0..<10_000 where text.held == 0 { await Task.yield() }
        #expect(text.held > 0)
        let reports = await harness.scheduler.pathReportsHandled
        await harness.scheduler.trigger(.resumedFromSuspension)
        for _ in 0..<10_000 where await harness.scheduler.pathReportsHandled == reports { await Task.yield() }
        text.release()
        await pass.value
        await harness.settle()
        await links.wait(forCount: 2)

        #expect(links.statuses.dropFirst().last?.path == .offline)
        links.stop()
    }

    /// PLAN 6.7 elevator: a full buffer, 3 minutes with no path, then the path is back.
    /// Nothing of any kind during; a check and one small piece after; playback never stops.
    @Test func aBufferCoversThreeMinutesWithoutAPathAndTheLinkComesBackWithACheck() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 4, repeats: 4))
        defer { harness.removeFiles() }
        await harness.start()
        let sim = ListeningSimulation(harness: harness)
        let start = sim.now
        await sim.press()
        await sim.run(until: start + 150)
        #expect(await sim.bufferedSeconds() > 400)

        await harness.report(.noPath)
        let outage = sim.now
        await sim.run(until: outage + 180, step: 1)
        #expect(sim.sent(from: outage, to: outage + 180).isEmpty)
        #expect(sim.checks(from: outage, to: outage + 180) == 0)
        #expect(harness.clock.sleeperCount == 0)

        await harness.report(.wifi)
        await sim.run(for: 60)
        let after = sim.sent(from: outage + 180, to: .infinity)
        #expect(sim.checks(from: outage + 180, to: outage + 181) == 1)
        #expect((after.first?.characters ?? .max) <= 80)
        #expect(sim.underruns.isEmpty)
        #expect(sim.localVoiceSeconds == 0)
        #expect(sim.violations.isEmpty, "\(sim.violations)")
    }
}

@Suite struct DeadLinkTests {
    /// PLAN 12: "30 minutes with the path 'satisfied' but no internet (at most one text
    /// request in the first 10 s, zero after)". The pre-flight check fails, so no text
    /// leaves; failed checks follow rule 2's schedule.
    @Test func aSatisfiedPathWithoutInternetSendsNoTextAfterTheFirstTenSeconds() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        harness.probe.answer { _ in .timedOut }
        await harness.start()
        let sim = ListeningSimulation(harness: harness)
        let start = sim.now
        await sim.press()
        await sim.run(until: start + 1800, step: 1)
        #expect(sim.sent(from: start, to: start + 10).count <= 1)
        #expect(sim.sent(from: start + 10, to: .infinity).isEmpty)
        // Checks every 5 s at first, then decaying to once a minute: far fewer than one a second.
        let checks = harness.checks.map(\.at)
        #expect(checks.count >= 20 && checks.count <= 80)
        #expect(zip(checks, checks.dropFirst()).allSatisfy { $1 - $0 >= 5 - 1e-9 })
        #expect(sim.violations.isEmpty, "\(sim.violations)")
    }

    /// Rule 2: on a link that has not been proven, a free check comes first.
    @Test func aCheckPrecedesTheFirstTextOnAnUnprovenLink() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        #expect(harness.requests.isEmpty)                    // the seek debounce first
        await harness.advance(by: 0.6)
        #expect(harness.checks.count == 1)
        #expect(harness.requests.count == 1)
        #expect(harness.checks[0].at <= harness.requests[0].at)
        #expect(harness.requests[0].request.session.generation == harness.checks[0].request.session.generation)
        #expect(harness.checkDiagnostics().map(\.verdict) == [.passed])
    }
}

@Suite struct CancellationTests {
    /// Rule 5: a request whose interface is gone is canceled only after 3 s of silence,
    /// one that still delivers or whose interface remains never.
    @Test func onlyAMayCancelAdviceCancels() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        #expect(harness.requests.count == 1)

        // Another Wi-Fi network on the same interface: nothing is canceled.
        await harness.report(NetworkPathReport(path: .available(NetworkIdentity(
            primary: NetworkInterface(kind: .wifi, name: "en0"), networkToken: "cafe"))))
        await harness.advance(by: 5)
        #expect(harness.provider.canceled.isEmpty)

        // The head arrived; then Wi-Fi goes and cellular takes over.
        await harness.answer(0, with: [.responseStarted(ResponseHead(status: 200, contentType: "audio/mpeg"))])
        await harness.report(.cellular)
        await harness.advance(by: 2)
        #expect(harness.provider.canceled.isEmpty)          // silent for 2 s only
        await harness.advance(by: 1.5)
        #expect(harness.provider.canceled == [harness.requests[0].request.id])

        // The canceled request ends; it is settled once, as canceled because its
        // network went away.
        await harness.answer(0, with: [.finished(SynthesisCompletion(
            report: AttemptReport(
                urlErrorCode: -999, requestStarted: true, bodyFullySent: true, httpStatus: 200, canceledByUs: true),
            timing: Responses.timing(0, 4)))])
        let settled = harness.requestDiagnostics()
        #expect(settled.count == 1)
        #expect(settled.first?.outcome == .startedThenDropped)
        #expect(settled.first?.canceledByUs == true)
        #expect(harness.provider.canceled.count == 1)
    }

    /// Rule 5: a response that keeps delivering is never aborted, even with its interface gone.
    @Test func aDeliveringResponseIsNotCanceledWhenItsInterfaceGoes() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        await harness.answer(0, with: [.responseStarted(ResponseHead(status: 200, contentType: "audio/mpeg"))])
        await harness.report(.cellular)
        for start in stride(from: 0, to: Fixture.audio.count, by: 12_000) {
            await harness.advance(by: 2)
            await harness.answer(0, with: [.bytes(Fixture.audio.subdata(in: start..<min(start + 12_000, Fixture.audio.count)))])
        }
        #expect(harness.provider.canceled.isEmpty)
    }
}

@Suite struct DownloadAllowanceTests {
    /// With "Buffer on Wi-Fi Only" on (off by default since 2026-11-30): on cellular the far
    /// part of the ahead buffer is not asked for; playback's first five minutes are.
    @Test func farAheadBufferingWaitsForWiFi() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 4, repeats: 4), path: .cellular)
        defer { harness.removeFiles() }
        await harness.start()
        await harness.scheduler.setSettings(SchedulerSettings(downloadsOnWiFiOnly: true))
        let sim = ListeningSimulation(harness: harness)
        let start = sim.now
        await sim.press()
        await sim.run(until: start + 150)
        let buffered = await sim.bufferedSeconds()
        #expect(buffered > 240 && buffered < 360)            // about the near five minutes
        let gate = await harness.scheduler.gate
        #expect(gate.state(for: "a", now: sim.now) == .healthy)
        #expect(harness.requests.allSatisfy { $0.request.network == .unrestricted })

        await harness.report(.wifi)
        await sim.run(for: 60)
        #expect(await sim.bufferedSeconds() > 500)            // the rest of the ten minutes
        let restricted = harness.requests.filter { $0.request.network != .unrestricted }
        #expect(!restricted.isEmpty)
        #expect(restricted.allSatisfy { !$0.request.network.allowsCellular && !$0.request.network.allowsExpensive })
    }
}

/// F2 of design-2 §2.6: `SchedulerTrigger.prepareToPlay` runs the keyless check the next Play
/// would owe, and nothing else.
@Suite struct PrepareToPlayTests {
    private func opened(_ harness: SchedulerHarness, at sentence: Int = 0, voice: VoicePreference = .automatic) -> ListeningDemand {
        ListeningDemand(
            bookID: TestBook.id, playhead: SentencePosition(chapterIndex: 0, sentenceIndex: sentence), activity: .paused,
            seekGeneration: 1, voice: voice)
    }

    @Test func openingABookWarmsTheConnectionWithOneCheckAndNoText() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.scheduler.update(opened(harness))
        await harness.settle()
        #expect(harness.checks.isEmpty)
        await harness.trigger(.prepareToPlay)
        #expect(harness.checks.count == 1)
        #expect(harness.requests.isEmpty)
        // It is valid for 5 s: a second trigger at once owes nothing.
        await harness.trigger(.prepareToPlay)
        #expect(harness.checks.count == 1)
        // A Play within the 5 s needs no check of its own; the text goes on the same session.
        await harness.scheduler.update(ListeningDemand(
            bookID: TestBook.id, playhead: SentencePosition(chapterIndex: 0, sentenceIndex: 0),
            activity: .waitingForNetwork(since: harness.clock.now()), seekGeneration: 1,
            ramp: .start(anchor: SentencePosition(chapterIndex: 0, sentenceIndex: 0))))
        await harness.settle()
        try #require(harness.requests.count == 1)
        #expect(harness.checks.count == 1)
        #expect(harness.requests[0].request.session.generation == harness.checks[0].request.session.generation)
        // Long after, the check's validity is unchanged: another trigger checks again.
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        await harness.scheduler.update(opened(harness, at: 60))
        await harness.advance(by: 30)
        await harness.trigger(.prepareToPlay)
        #expect(harness.checks.count == 2)
    }

    @Test func nothingWhenTheVoiceHasTheSentenceOrTheOnDeviceVoiceWasChosen() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        let checks = harness.checks.count
        await harness.scheduler.update(opened(harness))
        await harness.advance(by: 30)
        // The playhead's sentence is stored for the voice: nothing to warm.
        await harness.trigger(.prepareToPlay)
        #expect(harness.checks.count == checks)
        // The on-device voice chosen: no cloud at all.
        await harness.scheduler.update(opened(harness, at: 60, voice: .onDevice))
        await harness.trigger(.prepareToPlay)
        #expect(harness.checks.count == checks)
        #expect(harness.requests.count == 1)
    }

    /// CO7 in the package: with no config (or no consent: the facade then pushes none),
    /// nothing of any kind is sent.
    @Test func withNoConfigNothingIsSent() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([])
        await harness.scheduler.update(opened(harness))
        await harness.trigger(.prepareToPlay)
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 10)
        #expect(harness.checks.isEmpty)
        #expect(harness.requests.isEmpty)
    }

    /// With no path the gate allows no check (rule 1): the trigger sends nothing.
    @Test func withNoPathTheTriggerSendsNothing() async throws {
        let harness = try SchedulerHarness(path: .noPath)
        defer { harness.removeFiles() }
        await harness.start()
        await harness.scheduler.update(opened(harness))
        await harness.trigger(.prepareToPlay)
        #expect(harness.checks.isEmpty)
    }
}

/// The `.link` statuses of a scheduler's event stream, in order.
private final class LinkRecorder: Sendable {
    private final class Storage: Sendable {
        let statuses = Mutex<[LinkStatus]>([])
    }

    private let storage = Storage()
    private let task: Task<Void, Never>

    init(_ stream: AsyncStream<SchedulerEvent>) {
        let storage = self.storage
        task = Task {
            for await event in stream {
                if case .link(let link) = event { storage.statuses.withLock { $0.append(link) } }
            }
        }
    }

    var statuses: [LinkStatus] { storage.statuses.withLock { $0 } }

    func wait(forCount count: Int) async {
        for _ in 0..<10_000 where statuses.count < count { await Task.yield() }
    }

    func stop() { task.cancel() }
}
