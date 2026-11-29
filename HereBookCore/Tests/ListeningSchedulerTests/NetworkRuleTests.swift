import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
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
        #expect(harness.checks.count <= 1)
        #expect(sim.mostTimersArmed == 0)
        #expect(harness.monitor.monitorsCreated == 2)   // re-created by the play command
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
    /// Rule 5: a request whose interface is gone is cancelled only after 3 s of silence,
    /// one that still delivers or whose interface remains never.
    @Test func onlyAMayCancelAdviceCancels() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        #expect(harness.requests.count == 1)

        // Another Wi-Fi network on the same interface: nothing is cancelled.
        await harness.report(NetworkPathReport(path: .available(NetworkIdentity(
            primary: NetworkInterface(kind: .wifi, name: "en0"), networkToken: "cafe"))))
        await harness.advance(by: 5)
        #expect(harness.provider.cancelled.isEmpty)

        // The head arrived; then Wi-Fi goes and cellular takes over.
        await harness.answer(0, with: [.responseStarted(ResponseHead(status: 200, contentType: "audio/mpeg"))])
        await harness.report(.cellular)
        await harness.advance(by: 2)
        #expect(harness.provider.cancelled.isEmpty)          // silent for 2 s only
        await harness.advance(by: 1.5)
        #expect(harness.provider.cancelled == [harness.requests[0].request.id])

        // The cancelled request ends; it is settled once, as cancelled because its
        // network went away.
        await harness.answer(0, with: [.finished(SynthesisCompletion(
            report: AttemptReport(
                urlErrorCode: -999, requestStarted: true, bodyFullySent: true, httpStatus: 200, cancelledByUs: true),
            timing: Responses.timing(0, 4)))])
        let settled = harness.requestDiagnostics()
        #expect(settled.count == 1)
        #expect(settled.first?.outcome == .startedThenDropped)
        #expect(settled.first?.cancelledByUs == true)
        #expect(harness.provider.cancelled.count == 1)
    }

    /// Rule 5: a response that keeps delivering is never aborted, even with its interface gone.
    @Test func aDeliveringResponseIsNotCancelledWhenItsInterfaceGoes() async throws {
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
        #expect(harness.provider.cancelled.isEmpty)
    }
}

@Suite struct DownloadAllowanceTests {
    /// PLAN 6.3 "downloads default to Wi-Fi only": on cellular the far part of the ahead
    /// buffer is not asked for; playback's first five minutes are.
    @Test func farAheadBufferingWaitsForWiFi() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 4, repeats: 4), path: .cellular)
        defer { harness.removeFiles() }
        await harness.start()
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
