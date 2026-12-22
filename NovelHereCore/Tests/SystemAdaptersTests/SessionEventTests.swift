import Foundation
import ListeningContracts
import ListeningCoordinator
import Synchronization
import Testing
@testable import SystemAdapters

#if os(iOS)
import AVFAudio
import UIKit
#endif

/// The system's notifications as `SystemEvent` values (PLAN 7), through a notification
/// center of the test's own.
@Suite struct SessionEventTests {
    static let first = Notification.Name("nh.test.first")
    static let second = Notification.Name("nh.test.second")
    static let ignored = Notification.Name("nh.test.ignored")

    /// Every mapped notification reaches the sink in the order posted; one that stands for
    /// nothing, and any after `cancel`, do not.
    @Test func notificationsBecomeEventsInOrderUntilCanceled() {
        let center = NotificationCenter()
        let events = EventRecorder()
        let observation = NotificationEvents(
            center: center,
            mappings: [
                NotificationMapping(name: Self.first) { _ in .interruptionBegan() },
                NotificationMapping(name: Self.second) { notification in
                    .interruptionEnded(shouldResume: notification.userInfo?["resume"] as? Bool ?? false)
                },
                NotificationMapping(name: Self.ignored) { _ in nil },
            ],
            sink: events.record)
        center.post(name: Self.first, object: nil)
        center.post(name: Self.ignored, object: nil)
        center.post(name: Self.second, object: nil, userInfo: ["resume": true])
        #expect(events.recorded == [.interruptionBegan(), .interruptionEnded(shouldResume: true)])

        observation.cancel()
        center.post(name: Self.first, object: nil)
        #expect(events.recorded.count == 2)
    }

    /// The rules of PLAN 7 on what the session says: only the app's own deactivation is no
    /// interruption (one without a context is the system's), the recommendation ends it,
    /// only a lost output pauses. What the system said travels on for the diagnostics log.
    @Test func sessionNoticesStandForTheCoordinatorsEvents() {
        let byOtherApp = SessionDeactivation(source: 2, reason: 0)
        #expect(AudioSessionNotice.becameInactive(byOtherApp).event == .interruptionBegan(byOtherApp))
        #expect(AudioSessionNotice.becameInactive(SessionDeactivation()).event == .interruptionBegan())
        #expect(AudioSessionNotice.becameInactive(SessionDeactivation(source: 1)).event == nil)
        #expect(AudioSessionNotice.resumption(shouldResume: true).event == .interruptionEnded(shouldResume: true))
        #expect(AudioSessionNotice.resumption(shouldResume: false).event == .interruptionEnded(shouldResume: false))
        #expect(AudioSessionNotice.otherAudio(hasStopped: true).event == .otherAudioStopped)
        #expect(AudioSessionNotice.otherAudio(hasStopped: false).event == nil)
        #expect(AudioSessionNotice.mediaServicesReset.event == .mediaServicesReset)
        let lost = RouteChange(code: 2, previousRoute: AudioRoute(ports: [.carAudio]))
        #expect(AudioSessionNotice.routeChanged(lost).event == .routeChanged(lost))
        #expect(lost.reason == .oldDeviceUnavailable)
        #expect(RouteChange.oldDeviceUnavailable.reason == .oldDeviceUnavailable)
        // Every other reason, a reason this SDK does not name, and none at all.
        for code in [0, 1, 3, 4, 6, 7, 8, 99] {
            #expect(RouteChange(code: code).reason == .other, "\(code)")
        }
        #expect(RouteChange.other.reason == .other)
        #expect(RouteChange.other.code == nil)
    }

    #if os(iOS)
    /// The system's own notification names and payloads, posted on a test center. The
    /// session's deactivation and resumption contexts cannot be made outside the system, so
    /// only their absence is posted here.
    @Test func theSystemsNotificationsAreMapped() {
        let center = NotificationCenter()
        let events = EventRecorder()
        let observation = NotificationEvents(center: center, mappings: SystemSessionEvents.mappings, sink: events.record)
        defer { observation.cancel() }
        let lost = AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        let added = AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue
        center.post(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [AVAudioSessionRouteChangeReasonKey: lost])
        center.post(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [AVAudioSessionRouteChangeReasonKey: added])
        center.post(name: AVAudioSession.routeChangeNotification, object: nil)
        center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        center.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        let began: SystemEvent
        if #available(iOS 27, *) {
            center.post(name: AVAudioSession.didBecomeInactiveNotification, object: nil)
            center.post(name: AVAudioSession.resumptionRecommendationNotification, object: nil)
            began = .interruptionBegan()
        } else {
            // Before iOS 27: the interruption notification, whose beginning is the system's.
            let type = AVAudioSessionInterruptionTypeKey
            center.post(name: AVAudioSession.interruptionNotification, object: nil,
                        userInfo: [type: AVAudioSession.InterruptionType.began.rawValue])
            center.post(name: AVAudioSession.interruptionNotification, object: nil,
                        userInfo: [type: AVAudioSession.InterruptionType.ended.rawValue])
            began = .interruptionBegan(SessionDeactivation(source: 2))
        }
        #expect(events.recorded == [
            .routeChanged(.oldDeviceUnavailable), .routeChanged(RouteChange(code: 1)), .routeChanged(.other),
            .mediaServicesReset, .protectedDataAvailable, began, .interruptionEnded(shouldResume: false),
        ])
    }

    /// Before iOS 27 an interruption's notification stands for both: its beginning (with
    /// its reason) for the session going inactive, its end's `.shouldResume` for the
    /// resumption recommendation; one without a type stands for nothing.
    @Test func theInterruptionNotificationStandsForBoth() {
        func notice(_ info: [AnyHashable: Any]?) -> AudioSessionNotice? {
            SystemSessionEvents.notice(interruption: Notification(name: AVAudioSession.interruptionNotification, userInfo: info))
        }
        let type = AVAudioSessionInterruptionTypeKey
        let began = AVAudioSession.InterruptionType.began.rawValue
        let ended = AVAudioSession.InterruptionType.ended.rawValue
        #expect(notice([type: began]) == .becameInactive(SessionDeactivation(source: 2)))
        #expect(notice([type: began, AVAudioSessionInterruptionReasonKey: UInt(4)])
            == .becameInactive(SessionDeactivation(source: 2, reason: 4)))
        #expect(notice([type: ended]) == .resumption(shouldResume: false))
        #expect(notice([type: ended, AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue])
            == .resumption(shouldResume: true))
        #expect(notice(nil) == nil)
    }

    /// The route change's reason reaches the diagnostics log as the system's raw value, so
    /// the output going away (2) stays apart from a new device (1) and a configuration
    /// change (8); the previous outputs keep their kinds.
    @Test func theRouteChangesReasonIsKeptRaw() {
        let reasons: [AVAudioSession.RouteChangeReason] = [
            .unknown, .newDeviceAvailable, .oldDeviceUnavailable, .categoryChange, .override, .wakeFromSleep,
            .noSuitableRouteForCategory, .routeConfigurationChange,
        ]
        #expect(reasons.map { SystemSessionEvents.routeChange(reason: $0.rawValue, previousOutputs: nil).code } == [
            0, 1, 2, 3, 4, 6, 7, 8,
        ])
        let lost = SystemSessionEvents.routeChange(
            reason: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue, previousOutputs: [.carAudio])
        #expect(lost.reason == .oldDeviceUnavailable)
        #expect(lost.previousRoute?.ports == [.carAudio])
        let added = SystemSessionEvents.routeChange(
            reason: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue, previousOutputs: [.bluetoothA2DP])
        #expect(added.reason == .other)
        #expect(added.previousRoute?.ports == [.bluetoothA2DP])
        #expect(SystemSessionEvents.routeChange(reason: nil, previousOutputs: nil) == .other)
    }

    /// Heard from the phone only when every output is its speaker or receiver, or there is
    /// none; each port keeps its kind for the diagnostics log.
    @Test func theRouteTellsThePhoneFromEverythingElse() {
        #expect(SystemAudioSession.route(of: [.builtInSpeaker]).isPhoneSpeaker)
        #expect(SystemAudioSession.route(of: [.builtInReceiver]).isPhoneSpeaker)
        #expect(SystemAudioSession.route(of: []).isPhoneSpeaker)
        for port: AVAudioSession.Port in [.bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .headphones, .carAudio, .airPlay, .usbAudio] {
            #expect(!SystemAudioSession.route(of: [port]).isPhoneSpeaker, "\(port.rawValue)")
        }
        #expect(SystemAudioSession.route(of: [.bluetoothA2DP, .carAudio]).ports == [.bluetoothA2DP, .carAudio])
    }

    /// The environment's one stream carries the session's events (and the remote commands).
    @MainActor @Test func theEnvironmentStreamsTheSessionsEvents() async {
        let center = NotificationCenter()
        let system = SystemEnvironment(center: center)
        center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        var events = system.events.makeAsyncIterator()
        #expect(await events.next() == .mediaServicesReset)
    }
    #endif
}

/// Records what a sink is given.
final class EventRecorder: Sendable {
    private let events = Mutex<[SystemEvent]>([])

    var record: @Sendable (SystemEvent) -> Void {
        { [self] event in events.withLock { $0.append(event) } }
    }

    var recorded: [SystemEvent] { events.withLock { $0 } }
}
