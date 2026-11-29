import Foundation
import Testing
import CoreModel

@Suite struct TimeSourceTests {
    @Test func systemClockMovesForwardInSeconds() async throws {
        let clock = SystemTimeSource()
        let start = clock.now()
        try await Task.sleep(for: .milliseconds(50))
        let elapsed = clock.now() - start
        #expect(elapsed >= 0.04)
        #expect(elapsed < 5)
    }

    @Test func manualClockOnlyMovesWhenAdvanced() {
        let clock = ManualTimeSource()
        #expect(clock.now() == 0)
        clock.advance(by: 1.5)
        clock.advance(by: 60)
        #expect(clock.now() == 61.5)
        clock.advance(by: -10)   // ignored: monotonic
        clock.advance(by: 0)
        #expect(clock.now() == 61.5)
        #expect(ManualTimeSource(start: 100).now() == 100)
    }

    @Test func manualClockIsSafeAcrossTasks() async {
        let clock = ManualTimeSource()
        let shared: any TimeSource = clock
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<1000 {
                        clock.advance(by: 1)
                        _ = shared.now()
                    }
                }
            }
        }
        #expect(clock.now() == 8000)
    }
}
