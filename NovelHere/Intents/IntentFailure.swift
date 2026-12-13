import AppIntents
import Foundation
import Listening
import ListeningCoordinator
import ListeningShared

/// Why an intent could not do what it was asked, worded for Siri and the Shortcuts app.
///
/// The text is a `LocalizedStringResource`, so the system words it in the language of the
/// request rather than the app's (PLAN 8: English and Chinese both work). Playback failures
/// use the keys the screens use for them (`PlaybackError.message`), so they read the same.
nonisolated enum IntentFailure: Error, Equatable, CustomLocalizedStringResourceConvertible {
    /// The facade did not launch; the app's window says why.
    case launch(LaunchError)
    case playback(PlaybackError)
    /// The chapter (an entity or a number) is not in the book.
    case chapterNotFound
    /// PLAN 8's 5 s deadline passed before the command was carried out. It is not cut short
    /// (commands always finish), so this reports a delay, not a failure.
    case overdue

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .launch:
            "NovelHere couldn't start. Open the app to see why."
        case .playback(let error):
            Self.wording(of: error)
        case .chapterNotFound:
            "That chapter isn't in the book."
        case .overdue:
            "This is taking longer than usual. NovelHere will finish it in the background."
        }
    }

    private static func wording(of error: PlaybackError) -> LocalizedStringResource {
        switch error {
        case .noBookOpen:
            "Open a book first."
        case .bookUnavailable(.unknownBook):
            "The book is no longer in the library."
        case .bookUnavailable(.chapterOutOfRange):
            "That chapter isn't in the book."
        case .bookUnavailable(.textUnavailable):
            "The book's text can't be read. Import the book again."
        case .bookUnavailable(.storage):
            "The library database couldn't be read."
        case .bookUnavailable(.resourceNotFound):
            "Part of the book is missing."
        case .bookUnavailable(.replacementsUnfinished):
            "This chapter's replacements are still being applied. A slow rule may be the cause, in this book or in one that is downloading. You can turn a rule off in the last tab of its book's Contents."
        case .sessionActivationFailed:
            "Audio couldn't start. Another app may be using audio."
        case .renderer:
            "Audio couldn't start on this output."
        case .noVoiceAvailable:
            "No voice is available. Set up a server voice, or install a voice in the Settings app."
        }
    }
}

extension IntentFailure {
    /// A coordinator command, its typed failure as the intent's.
    @MainActor
    static func command<Value>(_ body: @MainActor () async throws(PlaybackError) -> Value) async throws(IntentFailure) -> Value {
        do throws(PlaybackError) {
            return try await body()
        } catch {
            throw .playback(error)
        }
    }
}
