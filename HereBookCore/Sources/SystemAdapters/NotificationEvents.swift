import Foundation
import ListeningCoordinator

/// One notification name and the `SystemEvent` a notification of it stands for (nil: none,
/// for example the session deactivated by the app itself).
struct NotificationMapping: Sendable {
    let name: Notification.Name
    let event: @Sendable (Notification) -> SystemEvent?
}

/// Observes notifications and hands what they stand for to a sink, on the posting thread and
/// in the order they were posted. The observers stay registered until `cancel()`; the app
/// makes one at launch and keeps it (PLAN 7: the handlers exist on a background launch with
/// no window).
final class NotificationEvents: Sendable {
    private let center: NotificationCenter
    /// Written once in `init`, read in `cancel`; removing an observer is thread-safe.
    private nonisolated(unsafe) let observers: [any NSObjectProtocol]

    init(center: NotificationCenter, mappings: [NotificationMapping], sink: @escaping @Sendable (SystemEvent) -> Void) {
        self.center = center
        observers = mappings.map { mapping in
            center.addObserver(forName: mapping.name, object: nil, queue: nil) { notification in
                if let event = mapping.event(notification) { sink(event) }
            }
        }
    }

    func cancel() {
        for observer in observers { center.removeObserver(observer) }
    }

    deinit {
        cancel()
    }
}

/// What one audio-session notification says (the iOS 27 session lifecycle, PLAN 7), before it
/// becomes a `SystemEvent`. Kept apart from `Notification` so the rules run in tests on any
/// platform.
enum AudioSessionNotice: Sendable, Equatable {
    /// `didBecomeInactiveNotification`: by the system (a call, Siri, another app's audio) or
    /// by the app's own deactivation.
    case becameInactive(bySystem: Bool)
    /// `resumptionRecommendationNotification`.
    case resumption(shouldResume: Bool)
    /// `routeChangeNotification`; only the loss of the output in use matters (Apple's rule
    /// for spoken audio: pause).
    case routeChanged(oldDeviceUnavailable: Bool)
    case mediaServicesReset

    var event: SystemEvent? {
        switch self {
        case .becameInactive(let bySystem): bySystem ? .interruptionBegan : nil
        case .resumption(let shouldResume): .interruptionEnded(shouldResume: shouldResume)
        case .routeChanged(let lost): .routeChanged(lost ? .oldDeviceUnavailable : .other)
        case .mediaServicesReset: .mediaServicesReset
        }
    }
}
