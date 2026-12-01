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
