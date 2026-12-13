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
        case .gaveWay:
            // Not a failure, and nothing in the app shows it: the coordinator never keeps
            // it as `lastError`, and the reader and the intents end quietly on it. Worded
            // all the same, so that a caller that shows every error says something true.
            String(localized: "A later command took this one's place.")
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
            String(localized: "This chapter's replacements are still being applied. A slow rule may be the cause, in this book or in one that is downloading. You can turn a rule off in the last tab of its book's Contents.")
        }
    }
}
