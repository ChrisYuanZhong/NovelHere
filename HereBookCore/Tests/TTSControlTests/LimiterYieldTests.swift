import CoreModel
import Foundation
import Testing
@testable import TTSControl

/// design-2 §1.5: a flight of a superseded speed or voice gives up its class slot, so the
/// new settings' first piece is not held behind it. Everything else the limiter enforces
/// still applies to it.
@Suite struct LimiterYieldTests {
    private func makeLimiter() -> (SlidingWindowRateLimiter, ManualTimeSource) {
        let clock = ManualTimeSource()
        return (SlidingWindowRateLimiter(clock: clock), clock)
    }

    private func grant(
        _ requestClass: RequestClass, on limiter: SlidingWindowRateLimiter, isPlaying: Bool = true
    ) -> RateLimitTicket? {
        if case .granted(let ticket) = limiter.tryAcquire(requestClass, isPlaying: isPlaying) { ticket } else { nil }
    }

    @Test func yieldingFreesTheClassSlot() throws {
        let (limiter, clock) = makeLimiter()
        let old = try #require(grant(.interactive, on: limiter))
        clock.advance(by: 1)
        // One interactive request in flight: the next one waits for it.
        #expect(limiter.tryAcquire(.interactive, isPlaying: true) == .waitForCompletion)
        #expect(limiter.yieldInFlightSlot(old))
        let usage = limiter.usage()
        #expect(usage.inFlight[.interactive] == nil)
        #expect(usage.yieldedInFlight == 1)
        // The new settings' first piece goes at once.
        let new = try #require(grant(.interactive, on: limiter))
        #expect(new.startedAt == 1)
        #expect(limiter.usage().inFlight[.interactive] == 1)
    }

    @Test func theStartStaysInTheWindowAndTheSpacingStands() throws {
        let (limiter, clock) = makeLimiter()
        let old = try #require(grant(.playback, on: limiter))
        limiter.yieldInFlightSlot(old)
        #expect(limiter.usage().startsInWindow == 1)
        #expect(limiter.usage().oldestStartInWindow == 0)
        // One second between any two grants, yielded or not.
        #expect(limiter.tryAcquire(.playback, isPlaying: true) == .retry(at: 1))
        clock.advance(by: 1)
        #expect(grant(.playback, on: limiter) != nil)
        #expect(limiter.usage().startsInWindow == 2)
    }

    @Test func theYieldedTicketStillSettles() throws {
        let (limiter, clock) = makeLimiter()
        let completed = try #require(grant(.playback, on: limiter))
        limiter.yieldInFlightSlot(completed)
        clock.advance(by: 1)
        let refunded = try #require(grant(.playback, on: limiter))
        limiter.yieldInFlightSlot(refunded)
        #expect(limiter.usage().yieldedInFlight == 2)

        // Completed: the start keeps counting.
        limiter.settle(completed, refund: false)
        #expect(limiter.usage().yieldedInFlight == 1)
        #expect(limiter.usage().startsInWindow == 2)
        // Never sent: the start leaves the window, as before.
        limiter.settle(refunded, refund: true)
        #expect(limiter.usage().yieldedInFlight == 0)
        #expect(limiter.usage().startsInWindow == 1)
        // Settling again changes nothing.
        limiter.refund(completed)
        #expect(limiter.usage().startsInWindow == 1)
    }

    @Test func yieldingTwiceOrAfterTheEndDoesNothing() throws {
        let (limiter, _) = makeLimiter()
        let ticket = try #require(grant(.download, on: limiter, isPlaying: false))
        #expect(limiter.yieldInFlightSlot(ticket))
        #expect(!limiter.yieldInFlightSlot(ticket))
        limiter.completed(ticket)
        #expect(!limiter.yieldInFlightSlot(ticket))
        #expect(limiter.usage().yieldedInFlight == 0)
        #expect(limiter.usage().inFlight.isEmpty)
    }

    /// A playback request that waits behind the in-flight limit holds downloads back
    /// (after 5 s); once the slot is yielded it may come back at once.
    @Test func aWaitingRequestMayComeBackWhenTheSlotIsYielded() throws {
        let (limiter, clock) = makeLimiter()
        let old = try #require(grant(.playback, on: limiter))
        clock.advance(by: 2)
        #expect(limiter.tryAcquire(.playback, isPlaying: true) == .waitForCompletion)
        limiter.yieldInFlightSlot(old)
        // The download yields to the waiting playback request: it may retry from now,
        // plus the spacing.
        #expect(limiter.tryAcquire(.download, isPlaying: true) == .retry(at: 3))
        #expect(grant(.playback, on: limiter) != nil)
    }

    /// The other classes' limits are not touched by a yield.
    @Test func otherClassesKeepTheirLimits() throws {
        let (limiter, clock) = makeLimiter()
        let interactive = try #require(grant(.interactive, on: limiter))
        clock.advance(by: 1)
        let playback = try #require(grant(.playback, on: limiter))
        limiter.yieldInFlightSlot(interactive)
        clock.advance(by: 1)
        #expect(limiter.tryAcquire(.playback, isPlaying: true) == .waitForCompletion)
        limiter.completed(playback)
        #expect(grant(.playback, on: limiter) != nil)
    }
}
