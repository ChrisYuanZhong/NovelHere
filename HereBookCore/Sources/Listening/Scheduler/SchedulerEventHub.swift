import Foundation
import ListeningShared
import Synchronization

/// Hands the scheduler's events to every reader of `SynthesisScheduler.events()`: a new
/// stream first gets the latest `.link` and the latest `.buffer` (two values, which
/// `StreamBroadcaster`'s one-value replay cannot give), then every event after it was
/// made, none dropped.
final class SchedulerEventHub: Sendable {
    private struct State {
        var subscribers: [UInt64: AsyncStream<SchedulerEvent>.Continuation] = [:]
        var link: LinkStatus?
        var buffer: BufferLevel?
        var lastID: UInt64 = 0
    }

    private let state = Mutex(State())

    func subscribe() -> AsyncStream<SchedulerEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: SchedulerEvent.self, bufferingPolicy: .unbounded)
        let id = state.withLock { state -> UInt64 in
            if let link = state.link { continuation.yield(.link(link)) }
            if let buffer = state.buffer { continuation.yield(.buffer(buffer)) }
            state.lastID += 1
            state.subscribers[state.lastID] = continuation
            return state.lastID
        }
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { _ = $0.subscribers.removeValue(forKey: id) }
        }
        return stream
    }

    func yield(_ event: SchedulerEvent) {
        state.withLock { state in
            switch event {
            case .link(let link): state.link = link
            case .buffer(let buffer): state.buffer = buffer
            case .audio: break
            }
            // Under the lock, so every reader sees the events in the order of the calls.
            for continuation in state.subscribers.values { continuation.yield(event) }
        }
    }
}

/// Hands `DownloadEvent`s to every reader of `SynthesisScheduler.downloadEvents()` (C14: a
/// stream of its own, so `SchedulerEvent`'s exhaustive switches stay): every event after
/// the stream was made, in the order of the calls, none dropped. Nothing is replayed.
final class DownloadEventHub: Sendable {
    private struct State {
        var subscribers: [UInt64: AsyncStream<DownloadEvent>.Continuation] = [:]
        var lastID: UInt64 = 0
    }

    private let state = Mutex(State())

    func subscribe() -> AsyncStream<DownloadEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: DownloadEvent.self, bufferingPolicy: .unbounded)
        let id = state.withLock { state -> UInt64 in
            state.lastID += 1
            state.subscribers[state.lastID] = continuation
            return state.lastID
        }
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { _ = $0.subscribers.removeValue(forKey: id) }
        }
        return stream
    }

    func yield(_ event: DownloadEvent) {
        state.withLock { state in
            for continuation in state.subscribers.values { continuation.yield(event) }
        }
    }
}
