import Foundation
import Network
import os

/// The device's network path as the fonts need it (`FontNetwork`). It only names what a
/// download that makes no progress waits for and how a failure reads; it gates nothing
/// (decision 34: HereBook starts a font download on any network).
nonisolated final class FontPathMonitor: Sendable {
    static let shared = FontPathMonitor()

    private let monitor = NWPathMonitor()
    private let path = OSAllocatedUnfairLock<FontNetwork?>(initialState: nil)

    private init() {
        monitor.pathUpdateHandler = { [path] update in
            let network: FontNetwork =
                if update.status != .satisfied {
                    .offline
                } else if update.usesInterfaceType(.cellular), !update.usesInterfaceType(.wifi), !update.usesInterfaceType(.wiredEthernet) {
                    .cellularOnly
                } else if update.isConstrained {
                    .lowDataMode
                } else {
                    .other
                }
            path.withLock { $0 = network }
        }
        monitor.start(queue: DispatchQueue(label: "com.chrisyuanzhong.HereBook.FontPathMonitor", qos: .utility))
    }

    /// `.other` until the first path is known.
    var network: FontNetwork { path.withLock { $0 ?? .other } }
}
