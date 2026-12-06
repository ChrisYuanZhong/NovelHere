import CoreModel
import Foundation
import ListeningShared
import ListeningTestSupport
import Testing
import TTSControl
@testable import ListeningScheduler

/// PLAN 5.3, 6.5: an edited "requests per minute" applies at once, and the starts and the
/// requests of the minute before the edit still count against it.
@Suite struct KeyLimiterTests {
    /// Asks once a second until `end`, settling every grant at once; the grant times.
    static func ask(
        _ limiter: KeyLimiter, clock: ManualListeningClock, until end: TimeInterval, _ requestClass: RequestClass = .playback
    ) -> [TimeInterval] {
        var granted: [TimeInterval] = []
        while clock.now() < end {
            if case .granted(let slot) = limiter.tryAcquire(requestClass, isPlaying: false) {
                granted.append(clock.now())
                slot.settle(refund: false)
            }
            clock.advance(by: 1)
        }
        return granted
    }

    /// The most starts in the 60 s up to and including any of `ends`.
    static func mostInAMinute(_ starts: [TimeInterval], endingAt ends: [TimeInterval]) -> Int {
        ends.map { end in starts.count { $0 > end - 60 && $0 <= end } }.max() ?? 0
    }

    /// "Requests at Once" (decision 96): a cap set by an edit counts the requests the
    /// limiter before it still has in flight.
    @Test func aRequestsAtOnceCapCountsTheRequestsBeforeTheEdit() {
        let clock = ManualListeningClock(start: 0)
        let limiter = KeyLimiter(requestsPerMinute: 20, clock: clock)
        guard case .granted(let running) = limiter.tryAcquire(.playback, isPlaying: true) else {
            Issue.record("not granted")
            return
        }
        limiter.setLimits(requestsPerMinute: 20, maxInFlightTotal: 1)
        clock.advance(by: 2)
        guard case .refused(retryAt: nil) = limiter.tryAcquire(.interactive, isPlaying: true) else {
            Issue.record("a second request was granted beside the one before the edit")
            return
        }
        running.settle(refund: false)
        guard case .granted = limiter.tryAcquire(.interactive, isPlaying: true) else {
            Issue.record("not granted after the request ended")
            return
        }
    }

    @Test func aLowerLimitCountsTheStartsBeforeTheEdit() {
        let clock = ManualListeningClock(start: 0)
        let limiter = KeyLimiter(requestsPerMinute: 20, clock: clock)
        let before = Self.ask(limiter, clock: clock, until: 10)
        #expect(before.count == 10)
        limiter.setLimits(requestsPerMinute: 8)
        let after = Self.ask(limiter, clock: clock, until: 200)
        // 6 of 8 (2 kept free), the 10 starts before the edit among them.
        #expect(Self.mostInAMinute(before + after, endingAt: after) == 6)
        #expect(after.first.map { $0 >= 60 } == true)
    }

    @Test func aHigherLimitTakesOverOnceTheEarlierStartsHaveLeftTheWindow() {
        let clock = ManualListeningClock(start: 0)
        let limiter = KeyLimiter(requestsPerMinute: 20, clock: clock)
        let before = Self.ask(limiter, clock: clock, until: 18)
        #expect(before.count == 18)
        limiter.setLimits(requestsPerMinute: 30)
        let after = Self.ask(limiter, clock: clock, until: 200)
        #expect(Self.mostInAMinute(before + after, endingAt: after) == 28)
        let later = after.filter { $0 >= 80 }
        #expect(Self.mostInAMinute(later, endingAt: later) == 28)
    }

    @Test func downloadsKeepTheirShareAcrossAnEdit() {
        let clock = ManualListeningClock(start: 0)
        let limiter = KeyLimiter(requestsPerMinute: 20, clock: clock)
        let before = Self.ask(limiter, clock: clock, until: 30, .download)
        #expect(before.count == 12)
        limiter.setLimits(requestsPerMinute: 19)
        let after = Self.ask(limiter, clock: clock, until: 200, .download)
        // 17 starts, of which two thirds (11) may be downloads.
        #expect(Self.mostInAMinute(before + after, endingAt: after) == 11)
    }

    /// A request in flight at the edit holds its in-flight slot and settles with the
    /// limiter that granted it; the spacing from the last start is kept as well.
    @Test func aRequestInFlightAtTheEditHoldsItsSlot() {
        let clock = ManualListeningClock(start: 0)
        let limiter = KeyLimiter(requestsPerMinute: 20, clock: clock)
        guard case .granted(let held) = limiter.tryAcquire(.playback, isPlaying: true) else {
            Issue.record("no slot")
            return
        }
        clock.advance(by: 0.5)
        limiter.setLimits(requestsPerMinute: 19)
        guard case .refused(let waiting) = limiter.tryAcquire(.playback, isPlaying: true) else {
            Issue.record("granted next to the request in flight")
            return
        }
        #expect(waiting == nil)
        #expect(limiter.usage().inFlight[.playback] == 1)

        held.settle(refund: false)
        #expect(limiter.usage().inFlight[.playback, default: 0] == 0)
        guard case .refused(let spaced) = limiter.tryAcquire(.playback, isPlaying: true) else {
            Issue.record("granted inside the spacing")
            return
        }
        #expect(spaced == 1)
        clock.advance(to: 1)
        guard case .granted = limiter.tryAcquire(.playback, isPlaying: true) else {
            Issue.record("refused after the spacing")
            return
        }
        #expect(limiter.usage().startsInWindow == 2)
    }

    /// design-2 §1.5: a flight of a superseded speed yields its class slot. The start stays
    /// in the window and the spacing after it stands; it settles as before.
    @Test func aYieldedSlotFreesItsClassButKeepsItsStart() {
        let clock = ManualListeningClock(start: 0)
        let limiter = KeyLimiter(requestsPerMinute: 20, clock: clock)
        guard case .granted(let old) = limiter.tryAcquire(.interactive, isPlaying: true) else {
            Issue.record("no slot")
            return
        }
        clock.advance(by: 1)
        guard case .refused(nil) = limiter.tryAcquire(.interactive, isPlaying: true) else {
            Issue.record("a second interactive request next to the first")
            return
        }
        old.yieldClassSlot()
        #expect(limiter.usage().inFlight[.interactive, default: 0] == 0)
        guard case .granted(let new) = limiter.tryAcquire(.interactive, isPlaying: true) else {
            Issue.record("the yielded slot was not free")
            return
        }
        #expect(limiter.usage().startsInWindow == 2)
        #expect(limiter.usage().inFlight[.interactive] == 1)
        // Both settle as before; a refund still takes the start out of the window.
        old.settle(refund: true)
        #expect(limiter.usage().startsInWindow == 1)
        new.settle(refund: false)
        #expect(limiter.usage().inFlight[.interactive, default: 0] == 0)
    }

    /// A retired limiter (an edited "requests per minute") honors a yield: its in-flight
    /// share no longer counts the ticket.
    @Test func aRetiredLimiterHonorsAYield() {
        let clock = ManualListeningClock(start: 0)
        let limiter = KeyLimiter(requestsPerMinute: 20, clock: clock)
        guard case .granted(let old) = limiter.tryAcquire(.interactive, isPlaying: true) else {
            Issue.record("no slot")
            return
        }
        limiter.setLimits(requestsPerMinute: 19)
        clock.advance(by: 1)
        guard case .refused(nil) = limiter.tryAcquire(.interactive, isPlaying: true) else {
            Issue.record("the retired limiter's request in flight was not counted")
            return
        }
        old.yieldClassSlot()
        guard case .granted = limiter.tryAcquire(.interactive, isPlaying: true) else {
            Issue.record("the retired limiter did not honor the yield")
            return
        }
        #expect(limiter.usage().startsInWindow == 2)
    }
}
