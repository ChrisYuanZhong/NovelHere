import CoreModel
import Foundation

/// What the reader's sheets (appearance; contents, bookmarks and search, PLAN 10) may ask of
/// the reader that presents them (`ReaderModel` implements it). The sheets read and call
/// nothing else of the reader; the facade they reach through `AppModel.services`
/// (bookmarks, search, fonts, theme pictures).
///
/// Main-actor and observable: a sheet that reads `appearance` or `isBookmarkedHere` in its
/// body updates when they change. `currentPosition` is read from the text on screen when
/// asked (the sheet opens with it; it is not observed while pages turn).
@MainActor
protocol ReaderNavigating: AnyObject, Observable {
    /// The book on screen.
    var bookID: String { get }

    /// How the reader sets the book (theme, font, sizes, spacing, page turn), as stored or
    /// as just set.
    var appearance: ReaderAppearance { get }

    /// Applies an appearance at once (the reader lays out again, keeping its place) and
    /// saves it for every book.
    func setAppearance(_ appearance: ReaderAppearance)

    /// The first character on screen: where the contents sheet marks "you are here" and
    /// where a bookmark made now goes.
    var currentPosition: TextPosition { get }

    /// Goes to a place (a TOC entry, a bookmark, a search hit) with `position` at the top
    /// of the screen, and with `mark` (UTF-16 offsets in that chapter's display text, a
    /// search hit) marked for a moment so the eye finds it. Stops following the voice.
    func jump(to position: TextPosition, mark: Range<Int>?)

    /// A bookmark of this book lies on the screen now.
    var isBookmarkedHere: Bool { get }

    /// Removes the bookmarks on the screen, or with none there adds one at
    /// `currentPosition`.
    func toggleBookmarkHere() async
}

/// A search hit's mark (`ReaderNavigating.jump(to:mark:)`), the same in the paged and the
/// scrolling reader.
enum SearchHitMark {
    /// How long a search hit stays marked.
    static let duration = Duration.seconds(2)
}
