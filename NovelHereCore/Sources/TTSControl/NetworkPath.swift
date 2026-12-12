import CoreModel
import Foundation

public enum NetworkInterfaceKind: Sendable, Hashable, CaseIterable {
    case wifi
    case cellular
    case wired
    /// Loopback, VPN tunnels and anything else.
    case other
}

/// One interface of a network path, as `NWInterface` names it ("en0", "pdp_ip0", "utun3").
public struct NetworkInterface: Sendable, Hashable {
    public var kind: NetworkInterfaceKind
    public var name: String

    public init(kind: NetworkInterfaceKind, name: String) {
        self.kind = kind
        self.name = name
    }
}

/// What tells one network from another (PLAN 6.7 rules 4 and 5): Wi-Fi and cellular differ
/// by the primary interface, two Wi-Fi networks by the token, VPN up and down by the flag.
public struct NetworkIdentity: Sendable, Hashable {
    /// The interface requests leave on: the first entry of `NWPath.availableInterfaces`.
    public var primary: NetworkInterface
    /// Any stable, non-secret text that differs between two networks on the same interface.
    /// Nil when the app cannot tell; two identities with a nil token on the same interface
    /// count as the same network.
    ///
    /// What `AzureTTS`'s path monitor puts here: the addresses of the path's IPv4 routers,
    /// sorted and joined, and nothing else (the routers of the two families become known at
    /// different moments, and a token that fell back to IPv6 gave one network two names in
    /// a row). A network without an IPv4 router has a nil token. `CloudGate.pathChanged`
    /// keeps the last identity it was told, a nil token included: a change of network seen
    /// first with a nil token is not told from staying.
    public var networkToken: String?
    public var vpnActive: Bool

    public init(primary: NetworkInterface, networkToken: String? = nil, vpnActive: Bool = false) {
        self.primary = primary
        self.networkToken = networkToken
        self.vpnActive = vpnActive
    }

    /// False for Wi-Fi <-> cellular, a different Wi-Fi network, and VPN up or down.
    public func isSameNetwork(as other: NetworkIdentity) -> Bool {
        guard primary == other.primary, vpnActive == other.vpnActive else { return false }
        guard let token = networkToken, let otherToken = other.networkToken else { return true }
        return token == otherToken
    }
}

/// The latest report of the path monitor, in Foundation-only terms. The app maps `NWPath`
/// to it (PLAN 6.7 rule 1):
/// - no report yet -> `.unknown`
/// - `.unsatisfied` -> `.none`
/// - `.satisfied` and `.requiresConnection` -> `.available` (a connection attempt is what
///   brings a `.requiresConnection` path up, so it is never treated as "no path").
///
/// Interface lists, "expensive", "constrained" and link quality never decide `.none`.
public enum NetworkPath: Sendable, Equatable {
    /// The monitor has not reported yet (cold start, or just re-created). Proves nothing:
    /// a reachability check comes first.
    case unknown
    /// No usable route. Nothing is sent: no text, no checks, no timers.
    case none
    /// A route exists. This proves nothing either; rule 2 decides.
    /// `interfaces` are all interfaces of the path, the primary one included.
    case available(NetworkIdentity, interfaces: Set<NetworkInterface>)

    public static func available(_ identity: NetworkIdentity) -> NetworkPath {
        .available(identity, interfaces: [identity.primary])
    }

    public var identity: NetworkIdentity? {
        if case .available(let identity, _) = self { identity } else { nil }
    }

    /// True when `interface` is still part of this path. Unknown paths say "yes": a request
    /// is never canceled on a guess.
    public func contains(_ interface: NetworkInterface) -> Bool {
        switch self {
        case .unknown: true
        case .none: false
        case .available(let identity, let interfaces): identity.primary == interface || interfaces.contains(interface)
        }
    }
}

/// The host a config talks to. Link trust is kept per host: two keys in one region share
/// the verdict, and the reachability check goes to the config's own host.
public struct HostKey: Hashable, Sendable, CustomStringConvertible {
    public let host: String

    public init(_ host: String) {
        self.host = host.lowercased()
    }

    public var description: String { host }
}

/// PLAN 6.7 rule 5: whether a running request may be canceled after the path changed.
public enum CancellationAdvice: Sendable, Equatable {
    /// Leave it to the idle timeout.
    case leaveRunning
    /// Its interface is gone but bytes arrived recently: ask again at this time.
    case recheck(at: TimeInterval)
    /// Its interface is gone and nothing arrived for 3 s: it may be canceled. Report the
    /// result with `canceledBecauseNetworkWentAway` set.
    case mayCancel
}

public enum PathChangeCancellation {
    /// A request is canceled only if the interface it started on is gone from the path
    /// AND it has received nothing for 3 s. A response that is delivering bytes is never
    /// aborted; a path update that leaves the request's interface in place cancels nothing.
    ///
    /// - Parameters:
    ///   - startedOn: the primary interface when the request was sent; nil if it was unknown.
    ///   - lastActivityAt: when the last byte arrived, or when the request was sent.
    public static func advice(
        startedOn: NetworkInterface?,
        path: NetworkPath,
        lastActivityAt: TimeInterval,
        now: TimeInterval,
        silenceSeconds: TimeInterval = RetryDefaults.pathChangeSilenceBeforeCancelSeconds
    ) -> CancellationAdvice {
        guard let startedOn, !path.contains(startedOn) else { return .leaveRunning }
        let silentUntil = lastActivityAt + silenceSeconds
        return now >= silentUntil ? .mayCancel : .recheck(at: silentUntil)
    }
}

/// Timeouts of a text request (PLAN 6.7 rule 5): idle 10 s and no total, so a response
/// that keeps delivering is never cut off; URLSession must never retry the POST by itself.
public struct TextRequestTimeouts: Sendable, Equatable {
    public var idleSeconds: TimeInterval = RetryDefaults.idleTimeoutSeconds

    public init() {}

    public init(idleSeconds: TimeInterval) {
        self.idleSeconds = idleSeconds
    }
}
