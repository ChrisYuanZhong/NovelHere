import Foundation
import ListeningContracts
import Network
import Synchronization

/// Where path updates come from: one system monitor, or a scripted one in this package's
/// tests. `start` is called once; `cancel` ends the updates for good.
protocol PathUpdateSource: Sendable {
    func start(_ onUpdate: @escaping @Sendable (PathSnapshot) -> Void)
    func cancel()
}

/// One default `NWPathMonitor`, started on a queue of its own.
struct SystemPathUpdateSource: PathUpdateSource {
    private let monitor = NWPathMonitor()

    func start(_ onUpdate: @escaping @Sendable (PathSnapshot) -> Void) {
        monitor.pathUpdateHandler = { onUpdate(PathSnapshot($0)) }
        monitor.start(queue: DispatchQueue(label: "NovelHere.AzureTTS.path"))
    }

    func cancel() {
        monitor.cancel()
    }
}

/// The system's path monitor as `NetworkPathMonitoring` (PLAN 6.7 rule 1). A satellite
/// path (`NWPath.isUltraConstrained`) is reported as no path (`PathSnapshot.report`).
///
/// Created by the app and handed to `Listening`, which calls `reports()` again on every
/// resume from suspension, return to foreground and play command: each call starts a new
/// system monitor, which is the guard against a stale report.
public struct SystemNetworkPathMonitor: NetworkPathMonitoring {
    private let makeSource: @Sendable () -> any PathUpdateSource

    public init() {
        self.init(makeSource: { SystemPathUpdateSource() })
    }

    /// For this package's tests: a scripted source instead of the system's monitor.
    init(makeSource: @escaping @Sendable () -> any PathUpdateSource) {
        self.makeSource = makeSource
    }

    public func reports() -> AsyncStream<NetworkPathReport> {
        let source = makeSource()
        let (stream, continuation) = AsyncStream.makeStream(of: NetworkPathReport.self, bufferingPolicy: .unbounded)
        continuation.onTermination = { _ in source.cancel() }
        let reporter = Mutex(PathReporter())
        // Yielded under the lock, so the reports are in the order of the updates.
        source.start { snapshot in
            reporter.withLock { _ = continuation.yield($0.report(for: snapshot)) }
        }
        return stream
    }
}
