import Foundation
import Synchronization

/// Hands every value it is given to any number of `AsyncStream` subscribers.
///
/// Used wherever one producer has several readers: the scheduler's `DownloadEvent`s (the
/// download runner), the coordinator's `NowPlayingSnapshot`s (the app's model, the
/// intents), the facade's observation streams. The scheduler's `SchedulerEvent`s replay two
/// values, the latest `.link` and `.buffer`, so they have a hub of their own
/// (`SchedulerEventHub`).
///
/// Invariants:
/// - Each `subscribe()` returns a new stream that gets every value yielded after the call
///   returned, in order. With `Replay.latest` it first gets the latest value yielded before
///   the call, if any.
/// - `Buffering.unbounded` keeps every value until the subscriber reads it (events that must
///   not be lost); `Buffering.newest` keeps only the newest unread one (snapshots of state,
///   where a slow reader should skip to the present).
/// - A subscriber that stops iterating, or whose task is canceled, is dropped; the others
///   are not affected. `finish()` ends every stream, also those subscribed later.
/// - `yield` never blocks and never calls into a subscriber.
public final class StreamBroadcaster<Element: Sendable>: Sendable {
    public enum Replay: Sendable {
        case none
        case latest
    }

    public enum Buffering: Sendable {
        case unbounded
        case newest
    }

    private struct State {
        var subscribers: [UInt64: AsyncStream<Element>.Continuation] = [:]
        var latest: Element?
        var lastID: UInt64 = 0
        var isFinished = false
    }

    private let state = Mutex(State())
    private let replay: Replay
    private let buffering: Buffering

    public init(replay: Replay = .none, buffering: Buffering = .unbounded) {
        self.replay = replay
        self.buffering = buffering
    }

    /// The latest value yielded, whatever `replay` says.
    public var latest: Element? {
        state.withLock { $0.latest }
    }

    /// Streams still being read: what a test checks to see a stopped reader dropped.
    var subscriberCount: Int {
        state.withLock { $0.subscribers.count }
    }

    public func subscribe() -> AsyncStream<Element> {
        subscribe(buffering: buffering)
    }

    /// `subscribe()` with a buffering of the subscriber's own: `.unbounded` for one that
    /// must see every value in order (a test that checks what was shown in between), where
    /// the broadcaster's own keeps only the newest.
    public func subscribe(buffering: Buffering) -> AsyncStream<Element> {
        let policy: AsyncStream<Element>.Continuation.BufferingPolicy = switch buffering {
        case .unbounded: .unbounded
        case .newest: .bufferingNewest(1)
        }
        let (stream, continuation) = AsyncStream.makeStream(of: Element.self, bufferingPolicy: policy)
        let id = state.withLock { state -> UInt64? in
            if replay == .latest, let latest = state.latest { continuation.yield(latest) }
            guard !state.isFinished else { return nil }
            state.lastID += 1
            state.subscribers[state.lastID] = continuation
            return state.lastID
        }
        guard let id else {
            continuation.finish()
            return stream
        }
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { _ = $0.subscribers.removeValue(forKey: id) }
        }
        return stream
    }

    public func yield(_ value: Element) {
        state.withLock { state in
            guard !state.isFinished else { return }
            state.latest = value
            // Under the lock, so every subscriber sees the values in the order of the calls.
            for continuation in state.subscribers.values { continuation.yield(value) }
        }
    }

    public func finish() {
        let subscribers = state.withLock { state -> [AsyncStream<Element>.Continuation] in
            state.isFinished = true
            defer { state.subscribers = [:] }
            return Array(state.subscribers.values)
        }
        for continuation in subscribers { continuation.finish() }
    }
}
