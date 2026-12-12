import Foundation
import TTSControl

/// Why there is no usable network, when the system gives a reason (PLAN 6.7 rule 1: the UI
/// then says so and links to Settings). From `NWPath.unsatisfiedReason` for a path report
/// and from `URLError.networkUnavailableReason` for a refused request.
public enum NetworkUnavailableReason: String, Sendable, Hashable, CaseIterable, Codable {
    /// Cellular data is switched off for NovelHere.
    case cellularDenied
    /// Wireless data is not permitted for NovelHere.
    case wifiDenied
    case localNetworkDenied
    case vpnInactive
    /// The request was not allowed to use cellular (Wi-Fi-only) and nothing else was there.
    case requestForbidsCellular
    /// The request was not allowed to use an expensive network.
    case requestForbidsExpensive
    /// Low Data Mode, and the request was not allowed to use a constrained network.
    case requestForbidsConstrained

    /// The request was refused because of its own `NetworkAllowance`, not because the
    /// device has no network: other requests may be flowing on the same path.
    public var isRequestRestriction: Bool {
        switch self {
        case .requestForbidsCellular, .requestForbidsExpensive, .requestForbidsConstrained: true
        case .cellularDenied, .wifiDenied, .localNetworkDenied, .vpnInactive: false
        }
    }
}

/// One update of the path monitor.
public struct NetworkPathReport: Sendable, Equatable {
    /// What `CloudGate.pathChanged` takes: `.none` for `.unsatisfied` and for a path that
    /// is ultra-constrained (satellite), `.available` for `.satisfied` and
    /// `.requiresConnection`.
    public var path: NetworkPath
    /// Low Data Mode: limits the ahead buffer to 5 minutes (PLAN 6.3).
    public var isConstrained: Bool
    /// Cellular or a personal hotspot.
    public var isExpensive: Bool
    public var unavailableReason: NetworkUnavailableReason?
    /// The path uses an ultra-constrained interface (`NWPath.isUltraConstrained`: satellite
    /// data, design-3 §6.3). NovelHere never opts in to such a path, so it counts as no path
    /// at all (`path` is `.none`): nothing is sent on it, not even a check, and playback
    /// counts the cloud as unable to play. This flag says why there is no path ("Waiting
    /// for a better connection").
    public var isUltraConstrained: Bool

    public init(
        path: NetworkPath, isConstrained: Bool = false, isExpensive: Bool = false,
        unavailableReason: NetworkUnavailableReason? = nil, isUltraConstrained: Bool = false
    ) {
        self.path = path
        self.isConstrained = isConstrained
        self.isExpensive = isExpensive
        self.unavailableReason = unavailableReason
        self.isUltraConstrained = isUltraConstrained
    }
}

/// The system's path monitor behind a protocol (PLAN 6.7 rule 1), so tests script the
/// network.
///
/// Implemented by `AzureTTS` on one default `NWPathMonitor` per call and by scripted fakes.
/// Called by `Listening`, which feeds every report to `CloudGate.pathChanged` and holds
/// back requests whose `NetworkAllowance` the latest report does not satisfy.
///
/// Invariants:
/// - Every call of `reports()` starts a **new** system monitor: the caller re-creates the
///   monitor on every resume from suspension, return to foreground and play command, as a
///   guard against a stale report. Until the new monitor's first report the caller treats
///   the path as `NetworkPath.unknown`.
/// - The stream yields each update of that monitor in order, the first one included, and
///   never invents one. Ending the iteration or dropping the stream cancels the monitor.
/// - Interface lists, "expensive", "constrained" and link quality never turn a path into
///   `.none`; only `.unsatisfied` does, and an ultra-constrained (satellite) path, which
///   NovelHere never uses (`NetworkPathReport.isUltraConstrained`).
public protocol NetworkPathMonitoring: Sendable {
    func reports() -> AsyncStream<NetworkPathReport>
}
