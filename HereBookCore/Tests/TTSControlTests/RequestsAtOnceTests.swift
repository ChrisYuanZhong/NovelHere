import CoreModel
import Foundation
import Testing
@testable import TTSControl

/// "Requests at Once" (decision 96): a cap on the requests in flight of every class
/// together, for a server that makes one answer at a time.
@Suite struct RequestsAtOnceTests {
    private static func grant(_ result: AcquireResult) -> RateLimitTicket? {
        if case .granted(let ticket) = result { ticket } else { nil }
    }

    @Test func oneAtOnceHoldsEveryOtherClassUntilTheRequestEnds() throws {
        let clock = ManualTimeSource()
        let limiter = SlidingWindowRateLimiter(
            configuration: RateLimiterConfiguration(requestsPerMinute: 20, maxInFlightTotal: 1), clock: clock)
        let first = try #require(Self.grant(limiter.tryAcquire(.playback, isPlaying: true, bufferedSeconds: 0)))
        clock.advance(by: 2)
        // Refilling would allow a second playback request, and a seek its own slot: not here.
        #expect(limiter.tryAcquire(.playback, isPlaying: true, bufferedSeconds: 0) == .waitForCompletion)
        #expect(limiter.tryAcquire(.interactive, isPlaying: true) == .waitForCompletion)
        #expect(limiter.tryAcquire(.download, isPlaying: true) == .waitForCompletion)
        #expect(limiter.tryAcquire(.voiceList, isPlaying: true) == .waitForCompletion)
        limiter.completed(first)
        #expect(Self.grant(limiter.tryAcquire(.interactive, isPlaying: true)) != nil)
    }

    /// A superseded request still runs on the server: yielding its class's slot doesn't
    /// free the server's.
    @Test func aYieldedRequestStillCounts() throws {
        let clock = ManualTimeSource()
        let limiter = SlidingWindowRateLimiter(
            configuration: RateLimiterConfiguration(requestsPerMinute: 20, maxInFlightTotal: 1), clock: clock)
        let old = try #require(Self.grant(limiter.tryAcquire(.playback, isPlaying: true)))
        #expect(limiter.yieldInFlightSlot(old))
        clock.advance(by: 2)
        #expect(limiter.tryAcquire(.playback, isPlaying: true) == .waitForCompletion)
        limiter.completed(old)
        #expect(Self.grant(limiter.tryAcquire(.playback, isPlaying: true)) != nil)
    }

    /// Without the cap (Azure) nothing changes: the per-class limits alone.
    @Test func noCapKeepsThePerClassLimits() throws {
        let clock = ManualTimeSource()
        let limiter = SlidingWindowRateLimiter(configuration: RateLimiterConfiguration(requestsPerMinute: 20), clock: clock)
        #expect(RateLimiterConfiguration(requestsPerMinute: 20).maxInFlightTotal == nil)
        _ = try #require(Self.grant(limiter.tryAcquire(.playback, isPlaying: true)))
        clock.advance(by: 1)
        #expect(Self.grant(limiter.tryAcquire(.interactive, isPlaying: true)) != nil)
        clock.advance(by: 1)
        #expect(Self.grant(limiter.tryAcquire(.download, isPlaying: true)) != nil)
    }

    /// Two at once: the third waits whatever its class.
    @Test func twoAtOnce() throws {
        let clock = ManualTimeSource()
        let limiter = SlidingWindowRateLimiter(
            configuration: RateLimiterConfiguration(requestsPerMinute: 20, maxInFlightTotal: 2), clock: clock)
        _ = try #require(Self.grant(limiter.tryAcquire(.playback, isPlaying: true)))
        clock.advance(by: 1)
        _ = try #require(Self.grant(limiter.tryAcquire(.download, isPlaying: true)))
        clock.advance(by: 1)
        #expect(limiter.tryAcquire(.interactive, isPlaying: true) == .waitForCompletion)
    }
}
