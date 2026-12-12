import CoreModel
import Foundation

/// What the reader's sheets (appearance; contents, bookmarks and search, PLAN 10) may ask of
/// the reader that presents them (`ReaderModel` implements it). The sheets read and call
/// nothing else of the reader; the facade they reach through `AppModel.services`
/// (bookmarks, search, fonts, theme pictures).
///
/// Main-actor and observable: a sheet that reads `appearance`, `isBookmarkedHere` or
/// `textVersion` in its body updates when they change. `currentStoredPosition` is read from
/// the text on screen when asked (the sheet opens with it; it is not observed while pages
/// turn).
///
/// Places cross here in the stored text (decision 121), as the contents' entries, the
/// bookmarks and everything the facade keeps are, with one exception: a search hit, which the
/// library finds in the shown text and the reader shows as it is (`jump(to:mark:)`).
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

    /// The first character on screen, as a place of the stored text: where the contents
    /// sheet marks "you are here" and where a bookmark made now goes. Its chapter is the
    /// chapter on screen (chapters are the same in both texts).
    var currentStoredPosition: TextPosition { get }

    /// Counts the changes of the book's shown text the reader has laid out (a text
    /// replacement added, changed or removed, decision 121): what was made from the shown
    /// text under another count (the search's hits) is of a text no longer shown. The
    /// reader follows the library's changes itself; nothing has to tell it.
    var textVersion: Int { get }

    /// Goes to a search hit with `position` at the top of the screen and `mark` marked for
    /// a moment so the eye finds it: both are offsets of that chapter's shown text, as the
    /// search gives them. Stops following the voice.
    func jump(to position: TextPosition, mark: Range<Int>?)

    /// Goes to a place of the stored text (a TOC entry, a bookmark), shown where the
    /// chapter's text has it now. Stops following the voice.
    func jump(toStored position: TextPosition)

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
