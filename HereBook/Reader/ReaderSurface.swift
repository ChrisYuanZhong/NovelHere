import CoreModel
import UIKit

/// What shows the book's text (PLAN 4.5): the paged reader (`PagedReaderController`, with
/// the slide, curl and none page turns, which it changes in place) or the scrolling reader
/// (`ScrollReaderController`, with Scroll and Scroll (Infinite), which it changes in place).
/// The reader's model drives it through this, and it reports back through
/// `ReaderModel+Surface`, so the reading position, listening, bookmarks and what the sheets
/// use stay in the model, apart from UIKit.
///
/// Offsets are UTF-16 offsets into a chapter's display text.
@MainActor
protocol ReaderSurface: AnyObject {
    /// The type to set chapters in; a change lays the text out again at the same place.
    func setStyle(_ style: ReaderTextStyle)

    /// The theme's page: its color, and its picture once read (behind the text, which
    /// scrolls over it in the scrolling reader).
    func setBackground(_ color: UIColor, picture: UIImage?)

    /// Shows `position` (on the page shown, or at the top of the scrolling text), reading its
    /// chapter first when that is another one. `mark` (a search hit, in that chapter) is
    /// marked for a moment.
    func show(_ position: TextPosition, mark: Range<Int>?)

    /// Brings the sentence read aloud into view, in its own chapter: nothing moves while it
    /// is where following leaves it (`isShowing(_:entirely: true)`); a short move is
    /// animated.
    func reveal(_ sentence: ListeningMark)

    /// The sentence read aloud, highlighted wherever it is shown; nil removes it.
    func paintListening(_ sentence: ListeningMark?)

    /// Whether the sentence is on screen: with `entirely`, where following it leaves the
    /// text as it is (its start on the page shown; all of it in the scrolling text's band);
    /// else at least partly in view.
    func isShowing(_ sentence: ListeningMark, entirely: Bool) -> Bool

    /// The reader's place now: the first character of the page the reader turned to (of
    /// the first line below the reading top, in the scrolling text), or the character jumped
    /// to, which is on screen; it stays the place across a new layout (a size, font or
    /// rotation change), which begins the page (or the band) with its line, so the place
    /// never drifts. Nil while no text is shown.
    var place: TextPosition? { get }

    /// What lies over the text (`ReaderChrome`): the page's footer gives way to the bars
    /// and to 回到朗读位置 (the scrolling text has no footer); bars that stay are kept off
    /// the text.
    func setChrome(_ chrome: ReaderChrome)

    /// The app went to the background or memory runs short: what is not on screen goes
    /// (chapters laid out ahead, pages kept beside the one shown, chapters and slices off the
    /// screen); it is made again when needed.
    func releaseMemory()

    /// Back in the foreground after `releaseMemory`: what the next turn needs is made ready
    /// again.
    func memoryReturned()

    // MARK: Scrubbing (design.md §1.8)

    /// The chapter on screen, as the scrubber sees it; nil while no text is at rest. The
    /// surface reports it again through `ReaderModel.surfaceSpanChanged(_:)` when the chapter
    /// on screen grows (a pagination or column report), and calls
    /// `ReaderModel.surfaceScrubInterrupted()` before anything lays the text out again or
    /// shows another place.
    func scrubSpan() -> ScrubSpan?

    /// A scrub of the chapter on screen begins: the menu goes, the surface's own moves stop,
    /// following the voice cannot move the text, other fingers cannot move it, and nothing
    /// is reported or saved until it ends.
    func beginScrub()

    /// Pages: the page index; scroll: the fraction of the chapter's range. Applied at most
    /// once per display frame.
    func scrub(to position: Double)

    /// It ended; `moved`: the place moves to what is shown, reported and saved once.
    func endScrub(moved: Bool)
}

/// A surface that cannot scrub yet: the hold opens nothing.
extension ReaderSurface {
    func scrubSpan() -> ScrubSpan? { nil }
    func beginScrub() {}
    func scrub(to position: Double) {}
    func endScrub(moved: Bool) {}
}
