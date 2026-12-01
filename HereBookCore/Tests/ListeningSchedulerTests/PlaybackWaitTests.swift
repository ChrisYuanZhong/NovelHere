import CoreModel
import Foundation
import ListeningShared
import ListeningTestSupport
import Testing
import TTSControl
@testable import ListeningScheduler

/// PLAN 6.5: a playback request that waits for a slot goes before the downloads, and after
/// 5 s of waiting it holds them back. When playback stops wanting audio its wait is dropped
/// (`KeyLimiter.cancelPlaybackWaits`), or the downloads would stay held until the playback
/// request in flight ends.
@Suite struct PlaybackWaitTests {
    private static func isGranted(_ acquired: KeyLimiter.Acquired) -> Bool {
        if case .granted(let slot) = acquired {
            slot.settle(refund: false)
            return true
        }
        return false
    }

    @Test func aDroppedPlaybackWaitNoLongerHoldsTheDownloadsBack() throws {
        let clock = ManualListeningClock(start: 0)
        let limiter = KeyLimiter(requestsPerMinute: 20, clock: clock)
        guard case .granted = limiter.tryAcquire(.playback, isPlaying: true) else {
            Issue.record("the first playback request gets a slot")
            return
        }
        clock.advance(by: 1)
        // The one playback slot is taken: the next playback request waits for it.
        #expect(!Self.isGranted(limiter.tryAcquire(.playback, isPlaying: true)))
        clock.advance(by: 6)
        #expect(!Self.isGranted(limiter.tryAcquire(.download, isPlaying: true)))
        limiter.cancelPlaybackWaits()
        #expect(Self.isGranted(limiter.tryAcquire(.download, isPlaying: true)))
    }
}
