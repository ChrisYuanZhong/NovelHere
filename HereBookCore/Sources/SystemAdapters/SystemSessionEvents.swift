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

    /// A deactivation without a readable context is taken as the system's: pausing for an
    /// interruption that was not one costs a tap, playing through one would talk over a call.
    static func notice(inactive notification: Notification) -> AudioSessionNotice {
        let context = notification.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext
        return .becameInactive(bySystem: context?.source != .app)
    }

    /// Without a readable context the interruption still ends, without resuming (PLAN 7:
    /// resume only on the system's recommendation).
    static func notice(resumption notification: Notification) -> AudioSessionNotice {
        let context = notification.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext
        return .resumption(shouldResume: context?.recommendation == .shouldResume)
    }

    static func notice(routeChange notification: Notification) -> AudioSessionNotice {
        let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        let reason = raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
        return .routeChanged(oldDeviceUnavailable: reason == .oldDeviceUnavailable)
    }
}
#endif
