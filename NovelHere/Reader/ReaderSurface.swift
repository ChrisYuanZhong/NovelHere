import CoreModel
import UIKit

/// What shows the book's text (PLAN 4.5): the paged reader (`PagedReaderController`, with
/// the slide, curl and none page turns, which it changes in place) or the scrolling reader
/// (`ScrollReaderController`, with Scroll and Scroll (Infinite), which it changes in place).
/// The reader's model drives it through this, and it reports back through
/// `ReaderModel+Surface`, so the reading position, listening, bookmarks and what the sheets
/// use stay in the model, apart from UIKit.
///
/// Offsets are UTF-16 offsets into a chapter's display text: the SHOWN text, with the book's
/// text replacements applied (decision 121). The model converts at its own edge, with the
/// map of the chapter the surface displays (`shownChapter`): what it saves and hands on is in
/// the stored text.
@MainActor
protocol ReaderSurface: AnyObject {
    /// The type to set chapters in; a change lays the text out again at the same place.
    func setStyle(_ style: ReaderTextStyle)

    /// The theme's page: its color, and its picture once read (behind the text, which
    /// scrolls over it in the scrolling reader).
    func setBackground(_ color: UIColor, picture: UIImage?)

    /// A jump to `position` (the contents, a bookmark, a search hit, the chapter buttons):
    /// shown on the page shown, or at the top of the scrolling text, its chapter read first
    /// when that is another one, and kept as the reader's place until the text moves; the
    /// scrolling text's Play starts there meanwhile (decision 93). `mark` (a search hit, in
    /// that chapter) is marked for a moment.
    func show(_ position: TextPosition, mark: Range<Int>?)

    /// The reader's place where the book opens, or after a switch of the page turn: shown and
    /// kept as `show` does, but no jump: the scrolling text's Play starts on the follow line
    /// once the text is shown (decision 118).
    func showReadingPlace(_ position: TextPosition)

    /// Brings the sentence read aloud into view, in its own chapter, as `kind` says
    /// (`Reveal`). The scrolling text moves it as `FollowLine` says in the readable band
    /// (continuous; the step style for `.follow` under Reduce Motion or VoiceOver): nothing
    /// moves while its first line is between the band's top and the follow line; the pages
    /// turn to the page holding its start unless that page is shown (requests-10, decision
    /// 64).
    func reveal(_ sentence: ListeningMark, as kind: Reveal)

    /// The sentence read aloud, highlighted wherever it is shown; nil removes it.
    func paintListening(_ sentence: ListeningMark?)

    /// Whether the sentence is on screen, at least partly in the readable band
    /// (`ReadableBand`, requests-6 decision 54): a line only under the Dynamic Island, over
    /// the home indicator, behind the bars shown or (the scrolling text) under the reader's
    /// player sheet is not on screen. The pages leave the sheet out: no turn brings a line
    /// under it above it.
    func isShowing(_ sentence: ListeningMark) -> Bool

    /// Whether the sentence starts on screen: the scrolling text with its first line's top in
    /// the readable band (`FollowLine.startsInside`), the pages with the page shown holding
    /// its start. Detached read-along follows again when the voice reaches such a sentence
    /// (requests-11 decision 73); one only running on from above the band, or from the page
    /// before, does not count, so following it would never pull the text back.
    func startsOnScreen(_ sentence: ListeningMark) -> Bool

    /// Whether Back to Listening Position's reveal (`Reveal.explicit`) would move the text now:
    /// not when the text already stands as near the sentence as it can (the scrolling text at
    /// a strip's end, or a chapter's title under the top bar at the book's start; the page
    /// holding the sentence's start shown, or one it fills from the page before). The button
    /// shows only while it would (requests-10).
    func revealMoves(_ sentence: ListeningMark) -> Bool

    /// Whether the reader's Play may start at `sentence`, the one listening stopped at
    /// (decision 118, `ReaderPlayStart`): the scrolling text with it laid out where the text
    /// is and its first line starting inside the readable band, so Play's reveal of it leaves
    /// the text where it is or moves it on, never back, or with the text standing as near it
    /// as the strip allows (`ScrollGeometry.playsStopped`). Never the pages, where Play starts
    /// at the page's first sentence.
    func playsStoppedSentence(_ sentence: ListeningMark) -> Bool

    /// The reader's player sheet came, moved or went (`ReaderModel.playerSheetFrame`): the
    /// scrolling text keeps room under its end for the last lines to rise above the compact
    /// sheet. Nothing moves.
    func playerSheetMoved()

    /// A hardware keyboard's arrow key: the pages turn one page, as a tap on an edge turns it;
    /// the scrolling text moves a screen's worth, as VoiceOver's three-finger swipe moves it.
    /// The user's own move. False when nothing moved (the book's ends, a scrub).
    @discardableResult
    func keyboardMove(forward: Bool) -> Bool

    /// The sentence menu is up over the text: read-along leaves the text alone under it.
    var isMenuUp: Bool { get }

    /// The chapter as the surface has it: the one drawn on screen, else the one made ready
    /// for the current layout; nil for a chapter it holds neither way. Its `map` is the map
    /// of the very text a place or a selection on screen is an offset of, and its
    /// `textVersion` says whether that is still the book's text (decision 121).
    func shownChapter(_ index: Int) -> ReaderChapter?

    /// The book's shown text changed under the same stored text (a text replacement added,
    /// changed or removed, decision 121). `place` is the reader's place in the new text: the
    /// text is laid out again around it, as after a change of font (never only recolored: the
    /// lines are other lines), the text of before staying on screen until the new one can be
    /// drawn. A search hit waiting to be marked, the menu, a scrub and a chapter on its way go
    /// with the old text; a rest of the old text is not reported once this was called.
    ///
    /// A replacement that changed nothing on screen moves nothing on screen: a chapter read
    /// again and set exactly as it is drawn (`ReaderChapter.isSetLike`) keeps its lines and
    /// pages (the scrolling text keeps its whole strip, untouched, when no chapter of it
    /// changed; the pages come back from the engine as they were), and where the chapter on
    /// screen did change, the place's line stays where it stands (the scrolling text) or
    /// begins the page (the pages, cut anew around it). The listening sentence stays marked
    /// on the same words of the text of before meanwhile (`ListeningMark.drawn`).
    func textChanged(at place: TextPosition)

    /// The text is shown in pages (the reader's Play with no listening progress starts at the
    /// first sentence that starts on the page, `ReaderPlayStart`).
    var showsPages: Bool { get }

    /// The reader's place now: the first character of the page the reader turned to (of
    /// the first line below the reading top, in the scrolling text), or the character jumped
    /// to, which is on screen; it stays the place across a new layout (a size, font or
    /// rotation change), which begins the page (or the band) with its line, so the place
    /// never drifts. Nil while no text is shown.
    var place: TextPosition? { get }

    /// Where the reader's Play, and every play of the book while the reader shows it
    /// (decision 118), starts with no listening progress (decision 93): the scrolling text's
    /// line on the follow line of the band now (`FollowLine.line`, `ScrollGeometry.playPlace`),
    /// whose sentence Play's reveal leaves where it is, so the text stays put and Stop then
    /// Play never walks it back, also right after the book opens (`showReadingPlace`); its
    /// `place` after a jump (`show`, kept until the text moves), at the strip's top unless the
    /// place an opening or a new layout keeps lies below the follow line's line
    /// (`ScrollPlayStart.placeGivesWay`), and while a chapter is on its way.
    /// The pages: their `place` (`ReaderPlayStart` finds the page's sentence).
    var playPlace: ReaderPlayPlace? { get }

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

/// How a reveal brings the listening sentence into view (`ReaderSurface.reveal`).
enum Reveal: Equatable {
    /// Read-along (requests-10 decision 64, after requests-6 decision 48): never fights the
    /// user. Nothing moves while a finger, momentum, a turn's animation, a scrub, the menu
    /// or a jump still waiting for its page has the text, and a move refused is not made
    /// later; a short move is animated, a longer one is not. Under Reduce Motion or VoiceOver
    /// the scrolling text moves in steps (`FollowLine.Style.step`).
    case follow
    /// Play, Read from Here, the reader's headphones, Back to Listening Position, the book
    /// opening at the sentence (decisions 39, 53, 58, 64, 69): the menu closes, a fling or our
    /// own animation stops, and the text glides there (`ReturnGlide`), or once a page turn ends
    /// turns one page toward it; with nothing on screen yet, or the app not in front, it is
    /// placed at once (`RevealPlan`). Only a scrub refuses it.
    case explicit

    /// Moves whatever the user is doing (all but read-along's following).
    var isExplicit: Bool { self == .explicit }
}
