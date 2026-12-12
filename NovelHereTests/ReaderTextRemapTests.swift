import CoreModel
import Foundation
import ListeningCoordinator
import ReaderLayout
import Testing
@testable import NovelHere

/// A stored text with one or more stretches replaced, as the library shows it (decision 121):
/// the shown text and the map between the two, made here by hand so the tests say what they
/// replace.
private struct Replaced {
    let stored: String
    let shown: String
    let map: OffsetMap

    /// Every `find` in `stored` becomes `replacement` (an empty one deletes it).
    init(_ stored: String, _ find: String, _ replacement: String) {
        let text = stored as NSString
        var edits: [(stored: Range<Int>, shownLength: Int)] = []
        var search = NSRange(location: 0, length: text.length)
        while true {
            let found = text.range(of: find, range: search)
            guard found.location != NSNotFound else { break }
            edits.append((found.location..<(found.location + found.length), (replacement as NSString).length))
            search = NSRange(location: found.location + found.length, length: text.length - found.location - found.length)
        }
        self.stored = stored
        shown = text.replacingOccurrences(of: find, with: replacement)
        map = OffsetMap(replacing: edits, storedLength: text.length)
    }

    /// The text nothing is replaced in.
    init(_ stored: String) {
        self.stored = stored
        shown = stored
        map = .identity(length: (stored as NSString).length)
    }

    /// The offset of the first `word` in the shown text.
    func shownOffset(of word: String) -> Int { (shown as NSString).range(of: word).location }

    /// The offset of the first `word` in the stored text.
    func storedOffset(of word: String) -> Int { (stored as NSString).range(of: word).location }

    func position(shownAt word: String, chapter: Int = 4) -> TextPosition {
        TextPosition(chapterIndex: chapter, utf16Offset: shownOffset(of: word))
    }

    /// The shown text set for the reader, as the loader hands it out under `version`.
    func chapter(_ index: Int = 4, version: Int = 0, theme: ReaderTheme = .paper) -> ReaderChapter {
        let content = ChapterContent(title: "一", text: shown)
        let text = ChapterText(content: content, appearance: ReaderAppearance(), palette: theme.palette)
        return ReaderChapter(index: index, title: content.title, text: text, map: map, textVersion: version)
    }
}

/// Decision 121, the coordinate rule on the reader's side: what the page shows is the shown
/// text, what the reader saves and hands on is a place of the stored text, converted with the
/// map of the chapter displayed; and across a change of the book's text the place goes
/// through the stored text into the new one.
struct ReaderTextRemapTests {
    private let stored = "他走进庭园。远处有人在唱歌。她停下脚步，听了很久。"

    @Test func aPlaceGoesThroughTheStoredTextToTheNewText() {
        // 庭园 was shown as 大花园; now the rule is gone, and another shortens 唱歌.
        let old = Replaced(stored, "庭园", "大花园")
        let new = Replaced(stored, "唱歌", "唱")
        let place = old.position(shownAt: "她停下")
        let moved = ReaderTextRemap.place(place, from: old.map, to: new.map)
        #expect(moved.chapterIndex == place.chapterIndex)
        #expect(moved.utf16Offset == new.shownOffset(of: "她停下"))
        // The offsets differ; the character does not.
        #expect(place.utf16Offset != moved.utf16Offset)
    }

    /// The reading place does not jump when the edit is elsewhere in the chapter: before the
    /// place the offset moves with the text, after it nothing moves at all.
    @Test func anEditElsewhereInTheChapterMovesTheOffsetNotThePlace() {
        let plain = Replaced(stored)
        for (find, replacement) in [("庭园", "大花园"), ("庭园", ""), ("脚步", "步子"), ("很久", "")] {
            let new = Replaced(stored, find, replacement)
            let place = plain.position(shownAt: "远处")
            let moved = ReaderTextRemap.place(place, from: plain.map, to: new.map)
            #expect(moved.utf16Offset == new.shownOffset(of: "远处"), "\(find) → \(replacement)")
            // And back, when the rule is removed again.
            #expect(ReaderTextRemap.place(moved, from: new.map, to: plain.map) == place, "\(find) → \(replacement)")
        }
    }

    @Test func aPlaceInsideAReplacedSpanSnapsToItsStart() {
        let old = Replaced(stored, "庭园", "大花园")
        // The page begins at 花, inside the replacement.
        let place = TextPosition(chapterIndex: 4, utf16Offset: old.shownOffset(of: "大花园") + 1)
        let saved = ReaderTextRemap.stored(place, in: old.map)
        #expect(saved.utf16Offset == old.storedOffset(of: "庭园"))
        // Shown again in the same text, it is the replacement's start.
        #expect(ReaderTextRemap.shown(saved, in: old.map).utf16Offset == old.shownOffset(of: "大花园"))
    }

    /// A place in text a new rule deletes is the first character kept after it.
    @Test func aPlaceInDeletedTextMovesToWhatFollowsIt() {
        let new = Replaced(stored, "远处有人在唱歌。", "")
        let place = TextPosition(chapterIndex: 4, utf16Offset: (stored as NSString).range(of: "有人").location)
        let moved = ReaderTextRemap.place(place, from: Replaced(stored).map, to: new.map)
        #expect(moved.utf16Offset == new.shownOffset(of: "她停下"))
    }

    @Test func anUnknownChapterKeepsItsOffset() {
        let place = TextPosition(chapterIndex: 9, utf16Offset: 321)
        #expect(ReaderTextRemap.stored(place, in: nil) == place)
    }

    @Test func aPlacePastTheNewEndIsClamped() {
        let new = Replaced(stored, "她停下脚步，听了很久。", "")
        let last = TextPosition(chapterIndex: 4, utf16Offset: (stored as NSString).length - 1)
        let moved = ReaderTextRemap.place(last, from: Replaced(stored).map, to: new.map)
        #expect(moved.utf16Offset == (new.shown as NSString).length - 1)
        // A chapter left with no text keeps its start.
        let empty = Replaced(stored, stored, "")
        #expect(ReaderTextRemap.place(last, from: Replaced(stored).map, to: empty.map).utf16Offset == 0)
    }

    /// A chapter's start is the same place in both texts, so a chapter button or a contents
    /// entry without an anchor needs no map.
    @Test func aChaptersStartIsItsStartInBothTexts() {
        for new in [Replaced(stored, "他走进", "有人走进了"), Replaced(stored, "庭园", ""), Replaced(stored)] {
            let start = TextPosition(chapterIndex: 2)
            #expect(ReaderTextRemap.shown(start, in: new.map) == start)
        }
    }

    // MARK: - The live place

    private let known = (shown: TextPosition(chapterIndex: 4, utf16Offset: 30), stored: TextPosition(chapterIndex: 4, utf16Offset: 26))

    /// The surface was sent to a place and still stands there, while the chapter it displays
    /// is still the old text's: the place's stored twin holds, not the displayed map's answer.
    @Test func aSurfaceStillWhereItWasSentHasThatPlacesStoredTwin() {
        let displayed = Replaced(stored, "庭园", "大花园大花园大花园")
        #expect(ReaderTextRemap.storedPlace(live: known.shown, known: known, map: displayed.map) == known.stored)
    }

    @Test func aSurfaceThatMovedIsConvertedWithTheMapOfTheChapterItDisplays() {
        let displayed = Replaced(stored, "庭园", "大花园")
        let live = displayed.position(shownAt: "她停下")
        let place = ReaderTextRemap.storedPlace(live: live, known: known, map: displayed.map)
        #expect(place == TextPosition(chapterIndex: 4, utf16Offset: displayed.storedOffset(of: "她停下")))
    }

    @Test func withNoSurfaceOrNoDisplayedChapterTheKnownPlaceStands() {
        #expect(ReaderTextRemap.storedPlace(live: nil, known: known, map: nil) == known.stored)
        let elsewhere = TextPosition(chapterIndex: 7, utf16Offset: 5)
        #expect(ReaderTextRemap.storedPlace(live: elsewhere, known: known, map: nil) == known.stored)
        #expect(ReaderTextRemap.storedPlace(live: nil, known: nil, map: nil) == nil)
    }

    // MARK: - Bookmarks on screen

    /// A page compared with the bookmarks by the stored text it covers: every replacement it
    /// touches whole.
    @Test func aScreensStoredSpanCoversTheReplacementsItTouches() {
        let text = Replaced(stored, "庭园", "大花园")
        let start = text.shownOffset(of: "大花园")
        // The page ends inside the replacement, and the next begins inside it.
        let first = ReaderTextRemap.storedSpan(of: 0...start, in: text.map)
        let second = ReaderTextRemap.storedSpan(of: (start + 1)...(start + 8), in: text.map)
        let replaced = text.storedOffset(of: "庭园")
        #expect(first == 0...(replaced + 1))
        #expect(second.lowerBound == replaced)
        #expect(second.upperBound == text.map.stored(fromShown: start + 8))
    }

    /// The bookmark toggle (attack-correctness 6): a bookmark made on a page that begins
    /// inside replaced text is stored at the replacement's start, and that page still finds
    /// it, so a second tap removes it.
    @Test func aBookmarkMadeInsideReplacedTextIsFoundOnItsPage() {
        let text = Replaced(stored, "庭园", "大花园")
        let pageStart = text.shownOffset(of: "大花园") + 2
        let page = pageStart...(pageStart + 10)
        let bookmark = ReaderTextRemap.stored(TextPosition(chapterIndex: 4, utf16Offset: pageStart), in: text.map)
        #expect(ReaderTextRemap.storedSpan(of: page, in: text.map).contains(bookmark.utf16Offset))
    }

    @Test func aScreenOfATextShownAsStoredCoversItsOwnOffsets() {
        #expect(ReaderTextRemap.storedSpan(of: 12...20, in: Replaced(stored).map) == 12...20)
        #expect(ReaderTextRemap.storedSpan(of: 7...7, in: Replaced(stored).map) == 7...7)
    }

    /// Review R1 (decision 121): a bookmark inside deleted text is shown by the screen that
    /// begins with the first character kept after it, so that screen's span covers the
    /// deleted text too, and the bookmark button finds it there. The screen that ends before
    /// a deletion does not cover it: each deleted stretch is on one page.
    @Test func aScreenThatBeginsAfterDeletedTextCoversIt() {
        let ad = "【广告】"
        let text = Replaced(ad + "他走进庭园。远处有人" + ad + "在唱歌。她停下脚步，听了很久。", ad, "")
        // The chapter's head: a bookmark at stored 0 is shown at the chapter's first page.
        let headBookmark = TextPosition(chapterIndex: 4, utf16Offset: 0)
        #expect(ReaderTextRemap.shown(headBookmark, in: text.map).utf16Offset == 0)
        #expect(ReaderTextRemap.storedSpan(of: 0...5, in: text.map) == 0...9)
        // In the chapter's middle: the page that ends before the deletion leaves it to the
        // page that begins after it.
        let cut = text.shownOffset(of: "在唱歌")
        #expect(text.map.shown(fromStored: 15) == cut)
        #expect(ReaderTextRemap.storedSpan(of: 0...(cut - 1), in: text.map) == 0...13)
        #expect(ReaderTextRemap.storedSpan(of: cut...(cut + 5), in: text.map) == 14...23)
        // A screen the deletion lies inside covers it as before.
        #expect(ReaderTextRemap.storedSpan(of: (cut - 2)...(cut + 1), in: text.map) == 12...19)
    }

    /// Review R1: text deleted at the chapter's end is on the screen that shows the
    /// chapter's last character, and a chapter deleted whole is covered whole.
    @Test func theScreenAtTheChaptersEndCoversWhatWasDeletedAfterIt() {
        let ad = "【广告】"
        let text = Replaced("她停下脚步，听了很久。" + ad, ad, "")
        #expect(ReaderTextRemap.storedSpan(of: 6...10, in: text.map) == 6...14)
        #expect(ReaderTextRemap.storedSpan(of: 0...5, in: text.map) == 0...5)
        let emptied = Replaced(ad, ad, "")
        #expect(ReaderTextRemap.storedSpan(of: 0...0, in: emptied.map) == 0...3)
        #expect(ReaderTextRemap.storedSpan(of: 0...0, in: .identity(length: 0)) == 0...0)
    }

    /// A bookmark's words are the shown text's, from where the chapter's map puts its
    /// stored place.
    @Test func aBookmarksSnippetIsTheShownTextAtItsStoredPlace() {
        let text = Replaced(stored, "庭园", "大花园")
        let chapter = ShownChapter(content: ChapterContent(title: "一", text: text.shown), offsets: text.map)
        let bookmark = text.storedOffset(of: "远处")
        #expect(BookmarkRow.snippet(of: chapter, atStored: bookmark).hasPrefix("远处有人在唱歌。"))
        // One made at the replaced word shows the replacement.
        #expect(BookmarkRow.snippet(of: chapter, atStored: text.storedOffset(of: "庭园")).hasPrefix("大花园。"))
    }
}

/// Decision 121: the follow highlight is the snapshot's sentence by its stored range, placed
/// with the map of the chapter the reader displays, never the coordinator's own shown range.
struct ListeningMarkPlacingTests {
    private let stored = "他走进庭园。远处有人在唱歌。她停下脚步，听了很久。"

    private func sentence(_ words: String, in text: Replaced, coordinator: Replaced) -> HighlightedSentence {
        let storedStart = text.storedOffset(of: words)
        let storedRange = storedStart..<(storedStart + (words as NSString).length)
        return HighlightedSentence(
            chapterIndex: 4, sentenceIndex: 1, utf16Range: coordinator.map.shown(fromStored: storedRange),
            storedRange: storedRange)
    }

    @Test func theHighlightIsTheStoredSentenceWhereTheDisplayedChapterHasIt() {
        // The page still shows the text of before the rule; the coordinator already has it.
        let page = Replaced(stored)
        let coordinator = Replaced(stored, "庭园", "大花园")
        let snapshot = sentence("远处有人在唱歌。", in: page, coordinator: coordinator)
        let mark = ListeningMark(snapshot).placed(in: page.map)
        let start = page.shownOffset(of: "远处")
        #expect(mark.utf16Range == start..<(start + 8))
        #expect(mark.utf16Range != snapshot.utf16Range)
        #expect(mark.storedRange == snapshot.storedRange)
        // Once the page shows the new text too, the same sentence is where that text has it.
        #expect(mark.placed(in: coordinator.map).utf16Range == snapshot.utf16Range)
    }

    @Test func aMarkFromTheSnapshotIsNamedByItsStoredRange() {
        let coordinator = Replaced(stored, "庭园", "大花园")
        let snapshot = sentence("她停下脚步，听了很久。", in: coordinator, coordinator: coordinator)
        let mark = ListeningMark(snapshot)
        #expect(mark.storedRange == snapshot.storedRange)
        #expect(mark.storedStart == TextPosition(chapterIndex: 4, utf16Offset: snapshot.storedRange.lowerBound))
        // Not placed yet: only a chapter shown as stored has it there.
        #expect(mark.utf16Range == snapshot.storedRange)
        #expect(mark.placed(in: Replaced(stored).map) == mark)
    }

    /// A sentence that covers a replacement covers the whole replacement.
    @Test func aSentenceOverAReplacementCoversAllOfIt() {
        let page = Replaced(stored, "庭园", "大花园")
        let storedRange = 0..<(("他走进庭园。" as NSString).length)
        let mark = ListeningMark(chapterIndex: 4, storedRange: storedRange, isActive: true).placed(in: page.map)
        #expect(mark.utf16Range == 0..<(("他走进大花园。" as NSString).length))
    }

    /// A sentence the displayed text no longer has (deleted there) is an empty range at its
    /// place, not another sentence's text.
    @Test func aSentenceTheDisplayedTextDeletedIsEmptyAtItsPlace() {
        let page = Replaced(stored, "远处有人在唱歌。", "")
        let start = (stored as NSString).range(of: "远处").location
        let mark = ListeningMark(chapterIndex: 4, storedRange: start..<(start + 8), isActive: true).placed(in: page.map)
        #expect(mark.utf16Range == start..<start)
    }

    /// Review R2 (decision 121): after a change of the book's text the reader's mark is
    /// placed in the new text at once, while the page (or the strip) of the text of before
    /// stays on screen until the new one is laid out. That page marks the sentence where
    /// its own chapter has it: the same words, not the new text's offsets on the old lines.
    @Test func aPageOfTheTextOfBeforeMarksTheSentenceWhereItsOwnChapterHasIt() {
        // On screen: 庭园 shown as 大花园. The rule was just removed, and the reader's mark
        // is already where the new text has the sentence, one unit earlier.
        let before = Replaced(stored, "庭园", "大花园")
        let now = Replaced(stored)
        let start = now.storedOffset(of: "远处")
        let mark = ListeningMark(chapterIndex: 4, storedRange: start..<(start + 8), isActive: true).placed(in: now.map)
        let onPage = before.shownOffset(of: "远处")
        #expect(mark.utf16Range == start..<(start + 8))
        #expect(onPage == start + 1)

        let oldPage = before.chapter(version: 0)
        #expect(mark.drawn(in: oldPage).utf16Range == onPage..<(onPage + 8))
        #expect(PageMarks(listening: mark.drawn(in: oldPage), chapter: 4).listening == onPage..<(onPage + 8))
        // The sentence is the same one, and still read aloud.
        #expect(mark.drawn(in: oldPage).storedRange == mark.storedRange)
        #expect(mark.drawn(in: oldPage).isActive)
        // The new text's page, once drawn, has it where the reader placed it.
        #expect(mark.drawn(in: now.chapter(version: 1)) == mark)
        // Another chapter's page, and a page with no chapter yet, take the mark as it came.
        #expect(mark.drawn(in: before.chapter(5)) == mark)
        #expect(mark.drawn(in: nil) == mark)
    }

    @Test func pausingKeepsBothRanges() {
        let page = Replaced(stored, "庭园", "大花园")
        let start = page.storedOffset(of: "远处")
        let mark = ListeningMark(chapterIndex: 4, storedRange: start..<(start + 8), isActive: true).placed(in: page.map)
        #expect(mark.paused.utf16Range == mark.utf16Range)
        #expect(mark.paused.storedRange == mark.storedRange)
        #expect(!mark.paused.isActive)
    }

    /// The same sentence at other offsets (the book's text changed) is no change of the
    /// listening sentence: read-along moves nothing.
    @Test func theSameSentenceAtOtherOffsetsDoesNotMoveTheText() {
        var readAlong = ReadAlong()
        readAlong.engage()
        let old = Replaced(stored)
        let new = Replaced(stored, "庭园", "大花园")
        let start = old.storedOffset(of: "远处")
        let sentence = ListeningMark(chapterIndex: 4, storedRange: start..<(start + 8), isActive: true)
        let before = sentence.placed(in: old.map)
        let after = sentence.placed(in: new.map)
        #expect(before.utf16Range != after.utf16Range)
        #expect(readAlong.sentenceChanged(from: before, to: after, startsOnScreen: true, isHeld: false) == nil)
        // Another sentence is followed as ever.
        let next = ListeningMark(chapterIndex: 4, storedRange: (start + 8)..<(start + 19), isActive: true).placed(in: new.map)
        #expect(readAlong.sentenceChanged(from: after, to: next, startsOnScreen: true, isHeld: false) == .follow)
    }
}

/// Decision 121: the in-book search's hits are offsets of the shown text, stale once the
/// reader shows another.
struct TextVersionMarkTests {
    @Test func resultsMadeUnderTheReadersVersionAreFresh() {
        var mark = TextVersionMark()
        mark.made(under: 3)
        mark.textChanged(to: 3)
        #expect(!mark.isStale)
    }

    @Test func aChangeOfTheReadersTextMakesTheResultsStale() {
        var mark = TextVersionMark()
        mark.made(under: 3)
        mark.textChanged(to: 4)
        #expect(mark.isStale)
        // They stay stale however often it changes, until they are made again.
        mark.textChanged(to: 5)
        #expect(mark.isStale)
        mark.made(under: 5)
        #expect(!mark.isStale)
    }

    @Test func withNoResultsNothingIsStale() {
        var mark = TextVersionMark()
        mark.textChanged(to: 9)
        #expect(!mark.isStale)
        mark.made(under: 9)
        mark.cleared()
        mark.textChanged(to: 10)
        #expect(!mark.isStale)
    }

    /// The search itself: its hits go stale with the reader's text, and only then.
    @MainActor @Test func aSearchWithNoQueryIsNeverStale() {
        let search = BookSearch()
        search.readerTextChanged(to: 1)
        search.readerTextChanged(to: 2)
        #expect(!search.isStale)
    }
}

/// Decision 121, reviews R3 and R4: what a surface does with a chapter read again after the
/// book's text changed. A chapter no text replacement changed keeps its lines and pages; one
/// that changed is laid out anew.
struct ReaderChapterRenewalTests {
    private let stored = "他走进庭园。远处有人在唱歌。她停下脚步，听了很久。"

    @Test func aChapterReadAgainWithTheSameTextIsSetLikeTheOneOnScreen() {
        let shown = Replaced(stored).chapter(version: 3)
        // A rule that matches nothing here, and the same text in other colors.
        #expect(shown.isSetLike(Replaced(stored, "没有的字", "x").chapter(version: 4)))
        #expect(shown.isSetLike(Replaced(stored).chapter(version: 4, theme: .dark)))
        // Another text, and another chapter with the same text.
        #expect(!shown.isSetLike(Replaced(stored, "庭园", "大花园").chapter(version: 4)))
        #expect(!shown.isSetLike(Replaced(stored).chapter(5, version: 4)))
    }

    /// The chapter on screen takes the new read's map and version and keeps the text it has
    /// drawn, so nothing is drawn again.
    @Test func aRenewedChapterKeepsItsTextAndTakesTheNewMapAndVersion() {
        // The same shown text under two maps: 庭园 written back by a second rule.
        let shown = Replaced(stored).chapter(version: 3)
        let replaced = (stored as NSString).range(of: "庭园")
        let map = OffsetMap(
            replacing: [(replaced.location..<(replaced.location + replaced.length), replaced.length)],
            storedLength: (stored as NSString).length)
        let read = ReaderChapter(index: 4, title: "二", text: Replaced(stored).chapter().text, map: map, textVersion: 4)
        let renewed = shown.renewed(by: read)
        #expect(renewed.text === shown.text)
        #expect(renewed.map == map)
        #expect(renewed.textVersion == 4)
        #expect(renewed.title == "二")
        // Another text is not taken over: it comes as it was read.
        let other = Replaced(stored, "庭园", "大花园").chapter(version: 4)
        #expect(shown.renewed(by: other).text === other.text)
    }

    /// Review R3: the paged reader keeps its layout engine across a change of the text, and
    /// the engine hands back pages kept for a text whatever place they were cut around. A
    /// text that replaces the one on screen is therefore cut anew around the reader's place;
    /// the same text again, and other chapters, keep their pages.
    @Test func thePagesOfATextThatReplacesTheOneOnScreenAreCutAnew() {
        let onScreen = Replaced(stored, "庭园", "大花园").chapter(version: 3)
        #expect(PagedTextChange.cutsAnew(Replaced(stored).chapter(version: 4), replacing: onScreen))
        #expect(!PagedTextChange.cutsAnew(Replaced(stored, "庭园", "大花园").chapter(version: 4), replacing: onScreen))
        #expect(!PagedTextChange.cutsAnew(Replaced(stored, "庭园", "大花园").chapter(version: 4, theme: .dark), replacing: onScreen))
        // The chapter beside the one on screen, whatever its text.
        #expect(!PagedTextChange.cutsAnew(Replaced(stored).chapter(5, version: 4), replacing: onScreen))
    }

    /// Review R4: the scrolling text keeps its strip, untouched, when every chapter of it
    /// read again is set as it is drawn; one chapter with another text has it laid out anew.
    @Test func theStripStandsUnlessOneOfItsChaptersIsAnotherText() {
        let drawn = Replaced(stored).chapter(version: 3)
        let same = Replaced(stored, "没有的字", "x").chapter(version: 4)
        let other = Replaced(stored, "唱歌", "唱").chapter(version: 4)
        #expect(ScrollReaderController.textCheckStep(drawn: drawn, read: same) == .stands)
        #expect(ScrollReaderController.textCheckStep(drawn: drawn, read: other) == .changed)
        // A chapter released from the strip meanwhile decides nothing.
        #expect(ScrollReaderController.textCheckStep(drawn: nil, read: other) == .stands)
    }

    /// Review R4: a chapter of the strip that did not change is renewed in place (its column
    /// stays, its chapter is of the book's text as it is now); one that changed is not.
    @Test func aStripsChapterIsRenewedOnlyByTheSameText() {
        let chapter = ScrollChapter(Replaced(stored).chapter(version: 3), layout: 7)
        let drawn = chapter.chapter.text
        #expect(!chapter.renew(with: Replaced(stored, "唱歌", "唱").chapter(version: 4)))
        #expect(chapter.chapter.textVersion == 3)
        #expect(chapter.chapter.text === drawn)
        #expect(chapter.renew(with: Replaced(stored, "没有的字", "x").chapter(version: 4)))
        #expect(chapter.chapter.textVersion == 4)
        #expect(chapter.chapter.text === drawn)
        #expect(chapter.layout == 7)
    }
}

/// Decision 121: a chapter set for the reader carries the map of its own text.
struct ReaderChapterMapTests {
    @Test func aChapterShownAsStoredHasTheIdentityMap() {
        let content = ChapterContent(title: "一", text: "第一段。\n第二段。")
        let text = ChapterText(content: content, appearance: ReaderAppearance(), palette: ReaderTheme.paper.palette)
        let chapter = ReaderChapter(index: 0, title: content.title, text: text)
        #expect(chapter.map == .identity(length: (content.text as NSString).length))
        #expect(chapter.textVersion == 0)
    }
}
