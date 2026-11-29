import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSControl
@testable import ListeningScheduler

/// Review probe: the user corrects the key while a request sent with the old key is in
/// flight. PLAN 6.7 `authFailed`: "Tried again after the config is edited". The old key's
/// 401, arriving after the edit, is about the old key and must not put the corrected
/// config back into `authFailed`.
@Suite struct ReviewKeyEditTests {
    @Test func aLateRejectionOfTheOldKeyDoesNotFailTheNewOne() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)

        var edited = Configs.a
        edited.keyFingerprint = "fp-a-corrected"
        await harness.scheduler.setConfigs([edited])
        await harness.settle()
        await harness.answer(0, with: Responses.status(401))

        let state = await harness.link().configs.first?.state
        #expect(state != .authFailed, "state \(String(describing: state))")
    }
}
