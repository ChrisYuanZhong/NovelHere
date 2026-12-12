import CoreModel
import Foundation
import ListeningContracts

/// Where an in-app Stop came from (requests-10b/10c, decision 68), for the diagnostics log
/// (`LifecycleDiagnostic.Event.listeningCleared`).
public enum ListeningStopPlace: Sendable, Equatable, CaseIterable {
    /// The reader's bottom bar.
    case reader
    /// The mini player above the tab bar.
    case miniPlayer
    /// The full player, at either height.
    case fullPlayer
    /// 听书's now-playing card.
    case listen

    /// Fixed numbers, so logs of different builds read the same.
    public var diagnosticCode: Int {
        switch self {
        case .reader: 1
        case .miniPlayer: 2
        case .fullPlayer: 3
        case .listen: 4
        }
    }
}

/// What reading position Stop writes with its delete (decision 68). Pure.
public enum StopReadingPlace {
    /// 1. A reader shows the book (`readerPlace` set): the reader's reading progress.
    /// 2. No listening position: nothing.
    /// 3. The listening position is the book's last progress (`LastProgress`): where
    ///    listening stopped (listened with the reader closed: the book reopens where the
    ///    voice stopped).
    /// 4. Else nothing: the reading position stays (the user read elsewhere since; its date
    ///    already ranks the book).
    public static func decide(
        readerPlace: TextPosition?, listening: TextPosition?, listeningSavedAt: Date?, reading: TextPosition?,
        readingSavedAt: Date?
    ) -> TextPosition? {
        if let readerPlace { return readerPlace }
        guard let listening else { return nil }
        let last = LastProgress.choose(
            reading: reading, readingSavedAt: readingSavedAt, listening: listening, listeningSavedAt: listeningSavedAt)
        return last == .listening ? listening : nil
    }
}

/// Whether a remote command (the lock screen, Control Center, CarPlay, a car's or headphones'
/// buttons) is carried out (decisions 68, 91). While the open book's listening is not the
/// active listening progress (a book stopped in the app, ended, never listened to, or only
/// opened to read: a "placeholder"), a play or a move would restart a book the listener
/// stopped or only read (a car connecting, a tap on AirPods): it is ignored.
/// Pause, stop and a speed change change nothing that matters and are carried out. Pure.
public enum RemoteGate {
    public static func accepts(_ command: RemoteCommand, isPlaceholder: Bool) -> Bool {
        guard isPlaceholder else { return true }
        switch command {
        case .play, .togglePlayPause, .nextTrack, .previousTrack, .seekForward, .seekBackward: return false
        case .pause, .stop, .changePlaybackRate: return true
        }
    }
}
