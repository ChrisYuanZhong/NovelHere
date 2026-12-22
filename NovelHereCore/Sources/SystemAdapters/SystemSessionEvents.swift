#if os(iOS)
import AVFAudio
import Foundation
import ListeningCoordinator
import UIKit

/// The system's notifications the coordinator's lifecycle runs on (PLAN 7), as `SystemEvent`
/// values: the audio session going inactive and the resumption recommendation (iOS 27's
/// replacement for the interruption notification), route changes, another app's audio
/// stopping, a media-services reset,
/// and protected data becoming available (the Keychain is readable again).
///
/// Foreground and background are not here: the app forwards its scene phase.
enum SystemSessionEvents {
    static let mappings: [NotificationMapping] = sessionStateMappings + [
        NotificationMapping(name: AVAudioSession.routeChangeNotification) { notification in
            notice(routeChange: notification).event
        },
        NotificationMapping(name: AVAudioSession.silenceSecondaryAudioHintNotification) { notification in
            notice(otherAudio: notification)?.event
        },
        NotificationMapping(name: AVAudioSession.mediaServicesWereResetNotification) { _ in
            AudioSessionNotice.mediaServicesReset.event
        },
        NotificationMapping(name: UIApplication.protectedDataDidBecomeAvailableNotification) { _ in
            .protectedDataAvailable
        },
    ]

    /// The session going inactive and the resumption recommendation: before iOS 27, the
    /// beginning and the end of an interruption.
    private static var sessionStateMappings: [NotificationMapping] {
        guard #available(iOS 27, *) else {
            return [NotificationMapping(name: AVAudioSession.interruptionNotification) { notice(interruption: $0)?.event }]
        }
        return [
            NotificationMapping(name: AVAudioSession.didBecomeInactiveNotification) { notification in
                notice(inactive: notification).event
            },
            NotificationMapping(name: AVAudioSession.resumptionRecommendationNotification) { notification in
                notice(resumption: notification).event
            },
        ]
    }

    /// Before iOS 27: an interruption's beginning is the system deactivating the session
    /// (source 2), its end a resumption recommended by `.shouldResume`.
    static func notice(interruption notification: Notification) -> AudioSessionNotice? {
        let info = notification.userInfo
        guard let rawType = info?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType)
        else { return nil }
        switch type {
        case .began:
            let reason = info?[AVAudioSessionInterruptionReasonKey] as? UInt
            return .becameInactive(SessionDeactivation(source: 2, reason: reason.flatMap { Int(exactly: $0) }))
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            return .resumption(shouldResume: options.contains(.shouldResume))
        @unknown default:
            return nil
        }
    }

    /// The context's source and interruption reason as raw values, for the diagnostics log; a
    /// deactivation without a readable context is taken as the system's
    /// (`AudioSessionNotice.event`).
    @available(iOS 27, *)
    static func notice(inactive notification: Notification) -> AudioSessionNotice {
        let context = notification.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext
        return .becameInactive(SessionDeactivation(
            source: context?.source.rawValue,
            reason: context?.interruptionContext.flatMap { Int(exactly: $0.reason.rawValue) }))
    }

    /// Without a readable context the interruption still ends, without resuming (PLAN 7:
    /// resume only on the system's recommendation).
    @available(iOS 27, *)
    static func notice(resumption notification: Notification) -> AudioSessionNotice {
        let context = notification.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext
        return .resumption(shouldResume: context?.recommendation == .shouldResume)
    }

    /// Nil without a readable type.
    static func notice(otherAudio notification: Notification) -> AudioSessionNotice? {
        guard let raw = notification.userInfo?[AVAudioSessionSilenceSecondaryAudioHintTypeKey] as? UInt,
              let type = AVAudioSession.SilenceSecondaryAudioHintType(rawValue: raw)
        else { return nil }
        return .otherAudio(hasStopped: type == .end)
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
