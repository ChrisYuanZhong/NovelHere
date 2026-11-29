import Foundation
import Synchronization

/// The wall clock, injected. `CoreModel.TimeSource` is the monotonic clock that limits
/// and retry rules run on; this is the calendar time that is stored: when a piece was
/// made or played, when a diagnostic was recorded, when link memory was saved.
///
/// Taken by `Storage` (diagnostic stamps, observation) and `AudioStore` (`createdAt`,
/// `lastPlayed`), and by `Listening` for `UsageLedger`'s `currentDate` closure
/// (`{ source.now() }`). No module reads `Date()` itself.
public protocol DateSource: Sendable {
    func now() -> Date
}

public struct SystemDateSource: DateSource {
    public init() {}

    public func now() -> Date { Date() }
}

/// A wall clock that only moves when told to, for tests. Unlike a monotonic clock it can
/// be set back, as a user can set the device's clock back.
public final class ManualDateSource: DateSource {
    private let current: Mutex<Date>

    public init(_ start: Date) {
        current = Mutex(start)
    }

    public func now() -> Date {
        current.withLock { $0 }
    }

    public func set(_ date: Date) {
        current.withLock { $0 = date }
    }

    public func advance(by seconds: TimeInterval) {
        current.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}
