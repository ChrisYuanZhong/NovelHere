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
    /// by the app's own deactivation, as its context says.
    case becameInactive(SessionDeactivation)
    /// `resumptionRecommendationNotification`.
    case resumption(shouldResume: Bool)
    /// `routeChangeNotification`: the coordinator pauses only for the loss of the output in
    /// use (Apple's rule for spoken audio); the reason and the previous outputs go to the
    /// diagnostics log.
    case routeChanged(RouteChange)
    /// `silenceSecondaryAudioHintNotification`: another app's primary audio stopped (true) or
    /// started. Its start needs no event: it interrupts a session that does not mix.
    case otherAudio(hasStopped: Bool)
    case mediaServicesReset

    /// `AVAudioSession.DeactivationContext.Source.app`'s raw value.
    static let appDeactivationSource = 1

    var event: SystemEvent? {
        switch self {
        // Only the app's own deactivation is no interruption. One without a readable context
        // is taken as the system's: pausing for an interruption that was not one costs a
        // tap, playing through one would talk over a call.
        case .becameInactive(let deactivation):
            deactivation.source == Self.appDeactivationSource ? nil : .interruptionBegan(deactivation)
        case .resumption(let shouldResume): .interruptionEnded(shouldResume: shouldResume)
        case .routeChanged(let change): .routeChanged(change)
        case .otherAudio(let hasStopped): hasStopped ? .otherAudioStopped : nil
        case .mediaServicesReset: .mediaServicesReset
        }
    }
}
