import Foundation

/// A command from the lock screen, Control Center, headphones, CarPlay or Siri's media
/// controls, as the app's `MPRemoteCommandCenter` handlers forward it.
public enum RemoteCommand: Sendable, Equatable {
    case play
    case pause
    case togglePlayPause
    case stop
    /// Previous / next track (the lock screen, Control Center, CarPlay, the Dynamic Island,
    /// headphones, a steering wheel): the buttons' Go Back / Go Forward step
    /// (`StepSettings.skip`, requests-9).
    case nextTrack
    case previousTrack
    /// Fast-forward and rewind, which cars often send from their physical buttons
    /// (decision 59): one Previous / Next step when the press or the hold ends; the start
    /// does nothing (no fast-forward).
    case seekForward(RemoteSeekPhase)
    case seekBackward(RemoteSeekPhase)
    case changePlaybackRate(Double)

    /// Which command this is in the diagnostics log (`LifecycleDiagnostic.Event
    /// .remoteCommand`): fixed numbers, so logs of different builds read the same. 7 and 8
    /// were the skip commands (±N s) of builds before decision 59.
    var diagnosticCode: Int {
        switch self {
        case .play: 1
        case .pause: 2
        case .togglePlayPause: 3
        case .stop: 4
        case .nextTrack: 5
        case .previousTrack: 6
        case .changePlaybackRate: 9
        case .seekForward(.began): 10
        case .seekForward(.ended): 11
        case .seekBackward(.began): 12
        case .seekBackward(.ended): 13
        }
    }
}

/// Where a fast-forward or rewind is (`MPSeekCommandEvent.type`): a press is a begin and an
/// end within about half a second, a hold the same with the button held in between.
public enum RemoteSeekPhase: Sendable, Equatable {
    case began
    case ended
}

/// Why the audio route changed, as far as the coordinator cares.
public enum RouteChangeReason: Sendable, Hashable {
    /// The output in use went away (headphones unplugged, Bluetooth gone): pause, as for a
    /// user pause (Apple's rule for spoken audio).
    case oldDeviceUnavailable
    /// Anything else: nothing to do beyond what `RendererEvent.engineReset` brings, except
    /// that a resume the system refused is retried soon after (`ActivationRetry`).
    case other
}

/// One `AVAudioSession.routeChangeNotification`: its reason as the system gives it and the
/// outputs before the change, for the coordinator's rule (`reason`) and the diagnostics log.
public struct RouteChange: Sendable, Equatable {
    /// The raw `AVAudioSession.RouteChangeReason`: 0 unknown, 1 new device available, 2 old
    /// device unavailable, 3 category change, 4 override, 6 wake from sleep, 7 no suitable
    /// route for the category, 8 route configuration change. Nil when the notification
    /// carried none.
    public var code: Int?
    /// The outputs before the change (`AVAudioSessionRouteChangePreviousRouteKey`), when the
    /// notification carried them.
    public var previousRoute: AudioRoute?

    public init(code: Int?, previousRoute: AudioRoute? = nil) {
        self.code = code
        self.previousRoute = previousRoute
    }

    /// `AVAudioSession.RouteChangeReason.oldDeviceUnavailable`'s raw value.
    public static let oldDeviceUnavailableCode = 2

    /// What the coordinator does about it: only the output in use going away pauses.
    public var reason: RouteChangeReason {
        code == Self.oldDeviceUnavailableCode ? .oldDeviceUnavailable : .other
    }

    /// The output in use went away, with nothing else known.
    public static let oldDeviceUnavailable = RouteChange(code: oldDeviceUnavailableCode)
    /// A change with no reason given.
    public static let other = RouteChange(code: nil)
}

/// What the system said about a deactivation of the session
/// (`AVAudioSession.DeactivationContext`), for the diagnostics log only: it tells another
/// app's audio from an output that went away.
public struct SessionDeactivation: Sendable, Equatable {
    /// The raw `AVAudioSession.DeactivationContext.Source`: 1 the app, 2 the system. Nil when
    /// the notification carried no context.
    public var source: Int?
    /// The raw `AVAudioSession.InterruptionReason` of the context's interruption: 0 another
    /// session, 2 built-in microphone muted, 3 scene backgrounded, 4 route disconnected,
    /// 5 device unauthenticated. Nil when the context has no interruption.
    public var reason: Int?

    public init(source: Int? = nil, reason: Int? = nil) {
        self.source = source
        self.reason = reason
    }
}

/// What the app feeds in from the system (PLAN 7). The coordinator's lifecycle state machine
/// runs on these events and on its own commands; tests inject them.
public enum SystemEvent: Sendable, Equatable {
    /// The system deactivated the session (iOS 27's `didBecomeInactiveNotification`: a call,
    /// Siri, another app's audio), with what it said about it.
    case interruptionBegan(SessionDeactivation = SessionDeactivation())
    /// Ended, with the system's resumption recommendation. Playback resumes only if it was
    /// playing when the interruption began and no pause command came during it (PLAN 7,
    /// "Siri pause").
    case interruptionEnded(shouldResume: Bool)
    case routeChanged(RouteChange)
    /// Another app's primary audio stopped while NovelHere is in the foreground
    /// (`silenceSecondaryAudioHintNotification`): a book that plays together with other apps
    /// may have the output to itself again (`claimAudioIfAlone`).
    case otherAudioStopped
    /// `mediaServicesWereResetNotification`: the coordinator calls `AudioRenderer.rebuild()`
    /// and activates the session again if it was playing.
    case mediaServicesReset
    case enteredBackground
    case enteredForeground
    /// `protectedDataDidBecomeAvailable`: the Keychain is readable again.
    case protectedDataAvailable
    case remoteCommand(RemoteCommand)
}

/// Whether playback keeps the process running (design-3 §5.2), as the download runner needs
/// it: a download goes on in the background while audio plays, and stops at the
/// coordinator's pause-grace end when nothing else keeps NovelHere running.
/// `PlaybackCoordinator.keepAlive` and `keepAliveChanges()`.
public enum PlaybackKeepAlive: Sendable, Hashable, CaseIterable {
    /// The lifecycle plays: the `audio` background mode keeps the process alive.
    case playing
    /// Paused within the keep-ready grace ("暂停后保持就绪"): the coordinator holds a UIKit
    /// background task until the grace ends.
    case pauseGrace
    /// Nothing of playback runs: no book, nothing played since the open or a stop, an
    /// interruption, and from the pause-grace end on (the grace elapsed, or its background
    /// task expired). A change from `.pauseGrace` to `.none` is the pause-grace end.
    case none
}

extension SystemEvent {
    /// Whether a chapter read inside the coordinator's gate gives way to this event
    /// (`CommandGate`): the listener's own commands from the lock screen or headphones, and
    /// what must reach the audio now (an interruption, a route that went away, the media
    /// services reset). The others can wait for the chapter.
    var overtakesChapterReads: Bool {
        switch self {
        case .remoteCommand, .interruptionBegan, .routeChanged, .mediaServicesReset: true
        case .interruptionEnded, .otherAudioStopped, .enteredBackground, .enteredForeground, .protectedDataAvailable: false
        }
    }
}

extension RemoteCommand {
    /// Whether the listener waits to hear something, or to be somewhere else, because of
    /// this command, as for the app's own play, seek and track step
    /// (`PlaybackCoordinator.waitedForByTheListener`). Pause, Stop and a speed read no
    /// chapter anybody waits for.
    var readsWhatTheListenerWaitsFor: Bool {
        switch self {
        case .play, .togglePlayPause, .nextTrack, .previousTrack, .seekForward, .seekBackward: true
        case .pause, .stop, .changePlaybackRate: false
        }
    }

    /// Whether the command takes the place of a command that waits for a chapter
    /// (`CommandGate.Urgency.listenerCommand`), which then ends without an error: all but a
    /// speed, which is no command about what plays.
    var takesOverWhatWaits: Bool {
        switch self {
        case .play, .pause, .togglePlayPause, .stop, .nextTrack, .previousTrack, .seekForward, .seekBackward: true
        case .changePlaybackRate: false
        }
    }
}
