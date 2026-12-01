import Foundation

/// A command from the lock screen, Control Center, headphones, CarPlay or Siri's media
/// controls, as the app's `MPRemoteCommandCenter` handlers forward it.
public enum RemoteCommand: Sendable, Equatable {
    case play
    case pause
    case togglePlayPause
    case stop
    /// Headphone and steering-wheel next / previous: `StepSettings.track`.
    case nextTrack
    case previousTrack
    /// The lock screen's skip buttons (PLAN 6.9): the interval they show
    /// (`RemoteCommandConfiguration.skipIntervalSeconds`) in listening seconds, landing on
    /// a sentence start.
    case skipForward(seconds: Double)
    case skipBackward(seconds: Double)
    case changePlaybackRate(Double)

    /// Which command this is in the diagnostics log (`LifecycleDiagnostic.Event
    /// .remoteCommand`): fixed numbers, so logs of different builds read the same.
    var diagnosticCode: Int {
        switch self {
        case .play: 1
        case .pause: 2
        case .togglePlayPause: 3
        case .stop: 4
        case .nextTrack: 5
        case .previousTrack: 6
        case .skipForward: 7
        case .skipBackward: 8
        case .changePlaybackRate: 9
        }
    }

    /// The interval of a skip; nil for the other commands.
    var skipSeconds: Double? {
        switch self {
        case .skipForward(let seconds), .skipBackward(let seconds): seconds
        default: nil
        }
    }
}

/// Why the audio route changed, as far as the coordinator cares.
public enum RouteChangeReason: Sendable, Hashable {
    /// The output in use went away (headphones unplugged, Bluetooth gone): pause, as for a
    /// user pause (Apple's rule for spoken audio).
    case oldDeviceUnavailable
    /// Anything else: nothing to do beyond what `RendererEvent.engineReset` brings.
    case other
}

/// What the app feeds in from the system (PLAN 7). The coordinator's lifecycle state machine
/// runs on these events and on its own commands; tests inject them.
public enum SystemEvent: Sendable, Equatable {
    /// `AVAudioSession.interruptionNotification`, began (a call, Siri, another app's audio).
    case interruptionBegan
    /// Ended, with the system's resumption recommendation. Playback resumes only if it was
    /// playing when the interruption began and no pause command came during it (PLAN 7,
    /// "Siri pause").
    case interruptionEnded(shouldResume: Bool)
    case routeChanged(RouteChangeReason)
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
/// coordinator's pause-grace end when nothing else keeps HereBook running.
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
