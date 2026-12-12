import Foundation
import Synchronization

/// Monotonic seconds from an arbitrary origin. Injected so limiters and retry logic can be
/// tested with a scripted clock.
public protocol TimeSource: Sendable {
    func now() -> TimeInterval
}

/// The system's monotonic clock. It keeps counting while the device sleeps, which is what
/// a rate limiter measured against a server's window needs.
public struct SystemTimeSource: TimeSource {
    public init() {}

    public func now() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }
}

/// A clock that only moves when told to. Safe to share between tasks.
public final class ManualTimeSource: TimeSource {
    private let current: Mutex<TimeInterval>

    public init(start: TimeInterval = 0) {
        current = Mutex(start)
    }

    public func now() -> TimeInterval {
        current.withLock { $0 }
    }

    /// Moves the clock forward. Negative values are ignored: the clock is monotonic.
    public func advance(by seconds: TimeInterval) {
        guard seconds > 0 else { return }
        current.withLock { $0 += seconds }
    }
}
