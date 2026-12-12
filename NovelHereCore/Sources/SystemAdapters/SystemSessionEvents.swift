#if os(iOS)
import AVFAudio
import Foundation
import ListeningCoordinator
import UIKit

/// The system's notifications the coordinator's lifecycle runs on (PLAN 7), as `SystemEvent`
/// values: the audio session going inactive and the resumption recommendation (iOS 27's
/// replacement for the interruption notification), route changes, a media-services reset,
/// and protected data becoming available (the Keychain is readable again).
///
/// Foreground and background are not here: the app forwards its scene phase.
enum SystemSessionEvents {
    static let mappings: [NotificationMapping] = [
        NotificationMapping(name: AVAudioSession.didBecomeInactiveNotification) { notification in
            notice(inactive: notification).event
        },
        NotificationMapping(name: AVAudioSession.resumptionRecommendationNotification) { notification in
            notice(resumption: notification).event
        },
        NotificationMapping(name: AVAudioSession.routeChangeNotification) { notification in
            notice(routeChange: notification).event
        },
        NotificationMapping(name: AVAudioSession.mediaServicesWereResetNotification) { _ in
            AudioSessionNotice.mediaServicesReset.event
        },
        NotificationMapping(name: UIApplication.protectedDataDidBecomeAvailableNotification) { _ in
            .protectedDataAvailable
        },
    ]

    /// The context's source and interruption reason as raw values, for the diagnostics log; a
    /// deactivation without a readable context is taken as the system's
    /// (`AudioSessionNotice.event`).
    static func notice(inactive notification: Notification) -> AudioSessionNotice {
        let context = notification.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext
        return .becameInactive(SessionDeactivation(
            source: context?.source.rawValue,
            reason: context?.interruptionContext.flatMap { Int(exactly: $0.reason.rawValue) }))
    }

    /// Without a readable context the interruption still ends, without resuming (PLAN 7:
    /// resume only on the system's recommendation).
    static func notice(resumption notification: Notification) -> AudioSessionNotice {
        let context = notification.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext
        return .resumption(shouldResume: context?.recommendation == .shouldResume)
    }

    static func notice(routeChange notification: Notification) -> AudioSessionNotice {
        let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        let previous = notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
        return .routeChanged(routeChange(reason: reason, previousOutputs: previous?.outputs.map(\.portType)))
    }

    /// The raw `AVAudioSession.RouteChangeReason` as it is (any value, also one this SDK does
    /// not name), and the outputs before the change, each as its kind.
    static func routeChange(reason: UInt?, previousOutputs: [AVAudioSession.Port]?) -> RouteChange {
        RouteChange(
            code: reason.flatMap { Int(exactly: $0) },
            previousRoute: previousOutputs.map(SystemAudioSession.route(of:)))
    }
}
#endif
