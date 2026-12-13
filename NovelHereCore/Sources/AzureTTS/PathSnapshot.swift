import Foundation
import ListeningContracts
import Network
import TTSControl

/// One update of `NWPathMonitor`, reduced to what a `NetworkPathReport` is made from. The
/// mapping is a pure function of this value, so it is tested without a network.
/// `PathReporter` turns the updates of one monitor into the reports that are sent.
struct PathSnapshot: Sendable, Equatable {
    enum Status: Sendable {
        case satisfied, unsatisfied, requiresConnection
    }

    struct Gateway: Sendable, Equatable {
        var address: String
        var isIPv4: Bool
    }

    var status: Status
    /// `NWPath.availableInterfaces`, in the system's order of preference.
    var interfaces: [NetworkInterface]
    var gateways: [Gateway] = []
    var isConstrained = false
    var isExpensive = false
    var unavailableReason: NetworkUnavailableReason?
    /// `NWPath.isUltraConstrained`: the path uses a satellite interface.
    var isUltraConstrained = false

    /// PLAN 6.7 rule 1: only `.unsatisfied` is "no path". Interface lists, "expensive" and
    /// "constrained" never decide that; `.requiresConnection` is a path, because a
    /// connection attempt is what brings it up. design-3 §6.3 adds one case: an
    /// ultra-constrained (satellite) path is no path, since NovelHere never opts in to one
    /// and no connection of its own may use it (C15 of the build plan: nothing is sent,
    /// not even a check).
    var report: NetworkPathReport {
        NetworkPathReport(
            path: path, isConstrained: isConstrained, isExpensive: isExpensive, unavailableReason: unavailableReason,
            isUltraConstrained: isUltraConstrained)
    }

    private var path: NetworkPath {
        guard status != .unsatisfied, !isUltraConstrained else { return .none }
        // A path that names no interface (one that still needs its connection) says
        // nothing about which network it is: unproven, a check comes first.
        guard let primary = interfaces.first else { return .unknown }
        return .available(
            NetworkIdentity(primary: primary, networkToken: networkToken, vpnActive: vpnActive),
            interfaces: Set(interfaces))
    }

    /// Tells two networks on one interface apart: the addresses of the IPv4 routers, and
    /// nothing else. Nil while none is known, which every reader takes as "cannot tell".
    ///
    /// One family only, because the routers of the two families become known, and can go
    /// away, at different moments: a token that fell back to the IPv6 routers gave one
    /// network two names in a row, which the gate reads as a change of network (a new
    /// session, a check owed, an early attempt at text). A network without any IPv4 router
    /// therefore has no token.
    private var networkToken: String? {
        let addresses = gateways.filter(\.isIPv4).map(\.address).sorted()
        return addresses.isEmpty ? nil : addresses.joined(separator: ",")
    }

    /// A tunnel is among the interfaces of the path. The system has no flag for it.
    private var vpnActive: Bool {
        interfaces.contains { interface in
            interface.kind == .other && Self.tunnelPrefixes.contains { interface.name.hasPrefix($0) }
        }
    }

    private static let tunnelPrefixes = ["utun", "ipsec", "ppp", "tun", "tap"]
}

extension PathSnapshot {
    init(_ path: NWPath) {
        self.init(
            status: Status(path.status),
            interfaces: path.availableInterfaces.map { NetworkInterface(kind: NetworkInterfaceKind($0.type), name: $0.name) },
            gateways: path.gateways.compactMap(Gateway.init),
            isConstrained: path.isConstrained,
            isExpensive: path.isExpensive,
            unavailableReason: NetworkUnavailableReason(path.unsatisfiedReason),
            isUltraConstrained: Self.isUltraConstrained(path))
    }

    /// Before iOS 26 there is no ultra-constrained (satellite) path.
    private static func isUltraConstrained(_ path: NWPath) -> Bool {
        if #available(iOS 26, macOS 26, *) { path.isUltraConstrained } else { false }
    }
}

extension PathSnapshot.Status {
    init(_ status: NWPath.Status) {
        self = switch status {
        case .satisfied: .satisfied
        case .unsatisfied: .unsatisfied
        case .requiresConnection: .requiresConnection
        @unknown default: .requiresConnection
        }
    }
}

extension PathSnapshot.Gateway {
    /// Nil for a gateway that is not named by an address.
    init?(_ endpoint: NWEndpoint) {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let address): self.init(address: "\(address)", isIPv4: true)
        case .ipv6(let address): self.init(address: "\(address)", isIPv4: false)
        default: return nil
        }
    }
}

extension NetworkInterfaceKind {
    init(_ type: NWInterface.InterfaceType) {
        self = switch type {
        case .wifi: .wifi
        case .cellular: .cellular
        case .wiredEthernet: .wired
        default: .other
        }
    }
}

extension NetworkUnavailableReason {
    /// Nil when the system gives no reason (`.notAvailable`).
    init?(_ reason: NWPath.UnsatisfiedReason) {
        switch reason {
        case .cellularDenied: self = .cellularDenied
        case .wifiDenied: self = .wifiDenied
        case .localNetworkDenied: self = .localNetworkDenied
        case .vpnInactive: self = .vpnInactive
        default: return nil
        }
    }
}
