import Foundation
import ListeningCoordinator
import ListeningShared

// How every screen words a playback command that failed (`NowPlayingSnapshot.lastError`).
extension PlaybackError {
    var message: String {
        switch self {
        case .noBookOpen:
            String(localized: "Open a book first.")
        case .bookUnavailable(let reason):
            reason.message
        case .sessionActivationFailed:
            String(localized: "Audio couldn't start. Another app may be using audio.")
        case .renderer:
            String(localized: "Audio couldn't start on this output.")
        case .noVoiceAvailable:
            String(localized: "No voice is available. Set up a server voice, or install a voice in the Settings app.")
        }
    }
}

extension BookTextError {
    var message: String {
        switch self {
        case .unknownBook:
            String(localized: "The book is no longer in the library.")
        case .chapterOutOfRange:
            String(localized: "That chapter isn't in the book.")
        case .textUnavailable:
            String(localized: "The book's text can't be read. Import the book again.")
        case .storage:
            String(localized: "The library database couldn't be read.")
        case .resourceNotFound:
            String(localized: "Part of the book is missing.")
        case .replacementsUnfinished:
            String(localized: "This chapter's replacements are still being applied. If it takes too long, turn off the slow rule in the last tab of the book's Contents.")
        }
    }
}
