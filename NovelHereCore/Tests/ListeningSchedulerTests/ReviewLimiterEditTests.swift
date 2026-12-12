import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSControl
@testable import ListeningScheduler

/// Review probe: PLAN 6.5 "at most 18 request starts in any rolling 60 s" per key. Editing a
/// config's "requests per minute" made the scheduler a new limiter for the key, whose
/// window log was empty: the starts of the last minute were forgotten and the key could be
/// sent more than its limit inside one window.
@Suite struct ReviewLimiterEditTests {
    @Test func editingRequestsPerMinuteKeepsTheStartsOfTheLastMinute() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let limiter = try #require(await harness.scheduler.keys["fp-a"]?.limiter)
        // The starts the scheduler made in the last 50 s, through the key's limiter.
        var started = 0
        for _ in 0..<40 {
            if case .granted(let slot) = limiter.tryAcquire(.interactive, isPlaying: true) {
                started += 1
                slot.settle(refund: false)
            }
            harness.clock.advance(by: 1.25)
        }
        try #require(started == 18)

        var edited = Configs.a
        edited.requestsPerMinute = 19
        await harness.scheduler.setConfigs([edited])
        let after = try #require(await harness.scheduler.keys["fp-a"]?.limiter)
        var more = 0
        for _ in 0..<5 {
            if case .granted(let slot) = after.tryAcquire(.interactive, isPlaying: true) {
                more += 1
                slot.settle(refund: false)
            }
            harness.clock.advance(by: 1.25)
        }
        // Still inside the same 60 s as the first start: at most 17 of 19 (2 kept free).
        #expect(started + more <= 17 + 1, "\(started + more) starts in under 60 s")
    }
}
