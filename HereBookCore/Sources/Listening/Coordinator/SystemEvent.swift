import Foundation

/// A command from the lock screen, Control Center, headphones, CarPlay or Siri's media
/// controls, as the app's `MPRemoteCommandCenter` handlers forward it.
public enum RemoteCommand: Sendable, Equatable {
    case play
    case pause
    case togglePlayPause
    case stop
    /// Headphone and steering-wheel next / previous: `ListeningPreferences.trackStep`.
    case nextTrack
    case previousTrack
    /// "skip ±15 s in true seconds, landing on the nearest sentence start" (PLAN 6.9).
    case skipForward(seconds: Double)
    case skipBackward(seconds: Double)
    case changePlaybackRate(Double)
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
