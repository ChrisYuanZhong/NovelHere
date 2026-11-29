import Foundation
import ListeningContracts
import TTSControl

/// The reports of one system monitor, in the order of its updates. It keeps a network's
/// token while its IPv4 router is unknown for a moment (a lease being renewed): without
/// that, a move to another network that passes through such a moment would be compared
/// with "cannot tell" on both sides and never be seen as a change.
///
/// One per `SystemNetworkPathMonitor.reports()` call, so a monitor that is created anew
/// starts from what the system says and from nothing remembered.
struct PathReporter: Sendable {
    /// The last token seen, and the primary interface it was seen on.
    private var held: (interface: NetworkInterface, token: String)?

    mutating func report(for snapshot: PathSnapshot) -> NetworkPathReport {
        var report = snapshot.report
        // Without a path, and on another interface, nothing of the old network is kept.
        guard case .available(var identity, let interfaces) = report.path else {
            held = nil
            return report
        }
        if let token = identity.networkToken {
            held = (identity.primary, token)
        } else if let held, held.interface == identity.primary {
            identity.networkToken = held.token
            report.path = .available(identity, interfaces: interfaces)
        } else {
            held = nil
        }
        return report
    }
}
