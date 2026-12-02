import CoreModel
import Foundation
import ListeningContracts
import Storage

/// The actions on the menu of HereBook's icon on the Home Screen (decision 77): touch and
/// hold the icon, then Continue Listening or Sleep Timer.
nonisolated enum HomeScreenAction: String, CaseIterable {
    /// Plays what "Audiobook Continue" plays (`ContinuePlan`).
    case continueListening = "com.chriszhong.HereBook.continueListening"
    /// Continue Listening, then the sleep timer at the length set on Settings → Siri
    /// Shortcuts (`SiriSleepTimerLength`).
    case sleepTimer = "com.chriszhong.HereBook.sleepTimer"
}

/// What the icon's menu shows (decision 77). Dynamic, not in Info.plist: the actions are
/// there only while Continue has a book to play, and Continue Listening names that book.
/// Pure: the app hands in the same values "Audiobook Continue" decides with.
///
/// - No book on the shelf, or books but none read, listened to or open: no actions (the
///   menu keeps the system's own items only).
/// - Otherwise both: Continue Listening with the book's title under it, and Sleep Timer with
///   when it stops.
nonisolated struct HomeScreenMenu: Equatable {
    /// The title of the book Continue plays.
    var bookTitle: String
    /// When Sleep Timer stops, in minutes.
    var sleepMinutes: Int

    /// The menu, or nil when it has no actions.
    /// - Parameters: as `ContinuePlan`'s, with the shelf's records for the title.
    static func make(
        openBookID: String?, isPlaying: Bool, positions: [String: BookPositions], books: [BookRecord],
        sleepMinutes: Int
    ) -> HomeScreenMenu? {
        guard !books.isEmpty,
              let plan = try? ContinuePlan(
                  openBookID: openBookID, isPlaying: isPlaying, positions: positions, books: Set(books.map(\.id))),
              let book = books.first(where: { $0.id == plan.bookID })
        else { return nil }
        return HomeScreenMenu(bookTitle: book.metadata.title, sleepMinutes: sleepMinutes)
    }
}
