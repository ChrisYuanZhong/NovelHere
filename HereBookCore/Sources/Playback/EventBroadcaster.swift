import Foundation
import ListeningContracts

/// The live subscribers of `AudioRenderer.events()`: every stream is unbounded and gets
/// every event sent after it was made.
///
/// Used by `EngineAudioRenderer` only.
struct EventBroadcaster {
    private var continuations: [UInt64: AsyncStream<RendererEvent>.Continuation] = [:]
    private var nextID: UInt64 = 0

    /// A new stream. `onEnd` is called, on an arbitrary thread, with the stream's id when
    /// its consumer drops it or is cancelled; the owner then calls `remove`.
    mutating func subscribe(onEnd: @escaping @Sendable (UInt64) -> Void) -> AsyncStream<RendererEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: RendererEvent.self, bufferingPolicy: .unbounded)
        let id = nextID
        nextID += 1
        continuation.onTermination = { _ in onEnd(id) }
        continuations[id] = continuation
        return stream
    }

    mutating func remove(_ id: UInt64) {
        continuations[id] = nil
    }

    var subscriberCount: Int { continuations.count }

    func send(_ event: RendererEvent) {
        for continuation in continuations.values { continuation.yield(event) }
    }
}
