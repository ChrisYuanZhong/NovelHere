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
    static let first = Notification.Name("hb.test.first")
    static let second = Notification.Name("hb.test.second")
    static let ignored = Notification.Name("hb.test.ignored")

    /// Every mapped notification reaches the sink in the order posted; one that stands for
    /// nothing, and any after `cancel`, do not.
    @Test func notificationsBecomeEventsInOrderUntilCanceled() {
        let center = NotificationCenter()
        let events = EventRecorder()
        let observation = NotificationEvents(
            center: center,
            mappings: [
                NotificationMapping(name: Self.first) { _ in .interruptionBegan },
                NotificationMapping(name: Self.second) { notification in
                    .interruptionEnded(shouldResume: notification.userInfo?["resume"] as? Bool ?? false)
                },
                NotificationMapping(name: Self.ignored) { _ in nil },
            ],
            sink: events.record)
        center.post(name: Self.first, object: nil)
        center.post(name: Self.ignored, object: nil)
        center.post(name: Self.second, object: nil, userInfo: ["resume": true])
        #expect(events.recorded == [.interruptionBegan, .interruptionEnded(shouldResume: true)])

        observation.cancel()
        center.post(name: Self.first, object: nil)
        #expect(events.recorded.count == 2)
    }

    /// The rules of PLAN 7 on what the session says: only the system's deactivation is an
    /// interruption, the recommendation ends it, only a lost output pauses.
    @Test func sessionNoticesStandForTheCoordinatorsEvents() {
        #expect(AudioSessionNotice.becameInactive(bySystem: true).event == .interruptionBegan)
        #expect(AudioSessionNotice.becameInactive(bySystem: false).event == nil)
        #expect(AudioSessionNotice.resumption(shouldResume: true).event == .interruptionEnded(shouldResume: true))
        #expect(AudioSessionNotice.resumption(shouldResume: false).event == .interruptionEnded(shouldResume: false))
        #expect(AudioSessionNotice.routeChanged(oldDeviceUnavailable: true).event == .routeChanged(.oldDeviceUnavailable))
        #expect(AudioSessionNotice.routeChanged(oldDeviceUnavailable: false).event == .routeChanged(.other))
        #expect(AudioSessionNotice.mediaServicesReset.event == .mediaServicesReset)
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
        center.post(name: AVAudioSession.didBecomeInactiveNotification, object: nil)
        center.post(name: AVAudioSession.resumptionRecommendationNotification, object: nil)
        #expect(events.recorded == [
            .routeChanged(.oldDeviceUnavailable), .routeChanged(.other), .routeChanged(.other), .mediaServicesReset,
            .protectedDataAvailable, .interruptionBegan, .interruptionEnded(shouldResume: false),
        ])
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
