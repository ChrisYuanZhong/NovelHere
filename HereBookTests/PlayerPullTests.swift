import CoreGraphics
import Foundation
import Testing
@testable import HereBook

/// The reader bar's swipe up (decision 82): the sheet's height under the finger, the
/// finger's speed at the lift, and where a let-go pull settles.
struct PlayerPullTests {
    @Test func theHeightPutsTheTopUnderTheFinger() {
        // A sheet 224 tall drawn from 618: the finger 100 points higher asks 100 more.
        #expect(PlayerPull.height(forTop: 518, reportedHeight: 224, reportedTop: 618, minimum: 24, maximum: 778) == 324)
        // Down past its bottom it stops at the minimum; up past large, at large.
        #expect(PlayerPull.height(forTop: 900, reportedHeight: 224, reportedTop: 618, minimum: 24, maximum: 778) == 24)
        #expect(PlayerPull.height(forTop: 0, reportedHeight: 224, reportedTop: 618, minimum: 24, maximum: 778) == 778)
    }

    @Test func aLetGoSettlesWhereTheTravelAndSpeedPoint() {
        let compact: CGFloat = 224
        let large: CGFloat = 778
        // Still: below half the compact height it goes, else the nearer height.
        #expect(PlayerPull.target(height: 100, velocity: 0, compact: compact, large: large) == .dismiss)
        #expect(PlayerPull.target(height: 120, velocity: 0, compact: compact, large: large) == .compact)
        #expect(PlayerPull.target(height: 480, velocity: 0, compact: compact, large: large) == .compact)
        #expect(PlayerPull.target(height: 520, velocity: 0, compact: compact, large: large) == .large)
        // A flick carries it: up from the bar to compact, down from compact away.
        #expect(PlayerPull.target(height: 90, velocity: -1500, compact: compact, large: large) == .compact)
        #expect(PlayerPull.target(height: 224, velocity: 1200, compact: compact, large: large) == .dismiss)
        #expect(PlayerPull.target(height: 400, velocity: -1000, compact: compact, large: large) == .large)
        // No large height known: never large.
        #expect(PlayerPull.target(height: 700, velocity: -2000, compact: compact, large: nil) == .compact)
    }

    @Test func theLiftsSpeedComesFromTheLastTenthOfASecond() {
        var velocity = PullVelocity()
        velocity.add(y: 800, at: 10.00)
        velocity.add(y: 760, at: 10.05)
        velocity.add(y: 720, at: 10.10)
        // Moving up 40 points every 50 ms.
        #expect(abs(velocity.velocity(liftedAt: 700, time: 10.125) - (-800)) < 0.01)
        // A finger that stopped before lifting lets go still.
        #expect(velocity.velocity(liftedAt: 720, time: 10.8) == 0)
        // Old moves are dropped as new ones come.
        velocity.add(y: 700, at: 11.0)
        #expect(velocity.samples.count == 1)
    }
}
