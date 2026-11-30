#if os(iOS)
    import Foundation
    import ListeningCoordinator
    import Network
    import Synchronization
    import UIKit

    /// What may keep a download from running in the background (design-3 §3.5): Background
    /// App Refresh (`UIApplication.backgroundRefreshStatus`, read on the main actor), Low
    /// Power Mode (`ProcessInfo.isLowPowerModeEnabled`) and Low Data Mode (the current path
    /// is constrained, from a path monitor of its own). The sheet reads it again on
    /// `NSProcessInfoPowerStateDidChange` and `backgroundRefreshStatusDidChangeNotification`.
    /// Whether a submission came back `unavailable` in this process is the runner's to add.
    public final class SystemBackgroundAvailability: BackgroundAvailabilityReading {
        private let monitor = NWPathMonitor()
        private let isConstrained = Mutex(false)

        public init() {
            monitor.pathUpdateHandler = { [weak self] path in
                self?.isConstrained.withLock { $0 = path.isConstrained }
            }
            monitor.start(queue: DispatchQueue(label: "HereBook.backgroundAvailability"))
        }

        deinit {
            monitor.cancel()
        }

        public func current() async -> BackgroundAvailability {
            let refresh = await MainActor.run { () -> BackgroundAvailability.Refresh in
                switch UIApplication.shared.backgroundRefreshStatus {
                case .available: .available
                case .denied: .denied
                case .restricted: .restricted
                @unknown default: .available
                }
            }
            return BackgroundAvailability(
                refresh: refresh, isLowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled,
                isLowDataMode: isConstrained.withLock { $0 })
        }
    }
#endif
