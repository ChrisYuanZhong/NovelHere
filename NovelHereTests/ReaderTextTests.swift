import CoreGraphics
import CoreModel
import ReaderFonts
import ReaderLayout
import Testing
@testable import NovelHere

/// What the reader sets and marks in a chapter's text: its style (reader-ui-11), the marks a
/// page draws (reader-ui-10), the selection's text and the sentence menu (reader-ui-4), the
/// pages found by range (reader-ui-23).
struct ReaderTextTests {
    private let imported = ImportedFont(
        postScriptName: "LXGWWenKai-Regular", familyName: "LXGW WenKai", displayName: "LXGW WenKai", fileName: "a.ttf")
    private let other = ImportedFont(
        postScriptName: "Other-Regular", familyName: "Other", displayName: "Other", fileName: "b.otc")

    private func style(_ appearance: ReaderAppearance = ReaderAppearance(), font: ReaderTextStyle.FontUse = .system)
        -> ReaderTextStyle
    {
        ReaderTextStyle(
            appearance: appearance, palette: ReaderTheme.paper.palette, language: "zh-Hans", displayScale: 3,
            longerSide: 874, font: font, boldText: false)
    }

    private func chapter(_ text: String) -> ReaderChapter {
        let content = ChapterContent(title: "One", text: text)
        return ReaderChapter(
            index: 2, title: "One",
            text: ChapterText(content: content, appearance: ReaderAppearance(), palette: ReaderTheme.paper.palette))
    }

    @Test func practiceChaptersUseTheCurrentTextArea() async {
        let text = chapter(String(repeating: "A line of sample text.\n", count: 12)).text
        let small = PageSpec(size: CGSize(width: 450, height: 120), insets: PageInsets())
        let large = PageSpec(size: CGSize(width: 450, height: 1600), insets: PageInsets())
        for scrolling in [true, false] {
            #expect(await ReaderOpening.exceedsScreen(text, in: small, scrolling: scrolling))
            #expect(await !ReaderOpening.exceedsScreen(text, in: large, scrolling: scrolling))
        }
    }

    // MARK: - The style (reader-ui-11)

    @Test func keepingTheScreenOnOrAnotherPageTurnLeavesTheStyleAlone() {
        var other = ReaderAppearance()
        other.keepsScreenOn = true
        other.pageTurn = .curl
        #expect(style(other) == style())
        var bigger = ReaderAppearance()
        bigger.fontSize = 24
        #expect(style(bigger) != style())
        #expect(!style(bigger).laysOutLike(style()))
    }

    @Test func aColorChangeLaysOutAlike() {
        var dark = ReaderAppearance()
        dark.themes.light = .dark
        let darkStyle = ReaderTextStyle(
            appearance: dark, palette: ReaderTheme.dark.palette, language: "zh-Hans", displayScale: 3, longerSide: 874,
            font: .system, boldText: false)
        #expect(darkStyle != style())
        #expect(darkStyle.laysOutLike(style()))
    }

    @Test func onlyTheFontInUseCounts() {
        let font = ReaderFont.imported(postScriptName: imported.postScriptName)
        let before = ReaderTextStyle.FontUse(font, imported: [], isUsable: { _ in false })
        let importedNow = ReaderTextStyle.FontUse(font, imported: [imported], isUsable: { _ in false })
        let anotherImported = ReaderTextStyle.FontUse(font, imported: [imported, other], isUsable: { _ in false })
        #expect(before == .imported(nil))
        #expect(importedNow == .imported(imported))
        #expect(anotherImported == importedNow)
        // The system font and a family ignore the imported fonts.
        #expect(ReaderTextStyle.FontUse(.system, imported: [other], isUsable: { _ in false }) == .system)
        let family = ReaderFont.family("Songti SC")
        let missing = ReaderTextStyle.FontUse(family, imported: [], isUsable: { _ in false })
        let usable = ReaderTextStyle.FontUse(family, imported: [other], isUsable: { $0 == "Songti SC" })
        #expect(missing != usable)
        #expect(usable == ReaderTextStyle.FontUse(family, imported: [], isUsable: { $0 == "Songti SC" }))
    }

    // MARK: - A page's marks (reader-ui-10)

    @Test func marksElsewhereInTheChapterAreNoneOnThePage() {
        let page = 1_000..<2_000
        let before = ListeningMark(chapterIndex: 3, utf16Range: 400..<450, isActive: true)
        let after = ListeningMark(chapterIndex: 3, utf16Range: 450..<500, isActive: true)
        // A sentence moving on two pages before this one does not draw it again.
        #expect(PageMarks(listening: before, chapter: 3).clipped(to: page) == PageMarks(listening: after, chapter: 3).clipped(to: page))
        #expect(PageMarks(listening: before, chapter: 3).clipped(to: page) == PageMarks())
    }

    @Test func marksOnThePageAreCutToIt() {
        let page = 1_000..<2_000
        let across = ListeningMark(chapterIndex: 3, utf16Range: 980..<1_020, isActive: false)
        let marks = PageMarks(listening: across, chapter: 3, mark: 1_990..<2_010, selection: 1_500..<1_520).clipped(to: page)
        #expect(marks.listening == 1_000..<1_020)
        #expect(marks.listeningIsPaused)
        #expect(marks.mark == 1_990..<2_000)
        #expect(marks.selection == 1_500..<1_520)
        // Pausing a sentence on the page draws it again.
        let playing = PageMarks(listening: ListeningMark(chapterIndex: 3, utf16Range: 980..<1_020, isActive: true), chapter: 3)
        #expect(playing.clipped(to: page) != PageMarks(listening: across, chapter: 3).clipped(to: page))
    }

    // MARK: - The selection and its menu (reader-ui-4)

    @Test func aPictureAloneHasNoTextToCopyOrLookUp() {
        let chapter = chapter("前文。\n\u{FFFC}\n后文。")
        let picture = ReaderSelection(chapterIndex: 2, range: 4..<5, extent: .sentence)
        #expect(picture.text(in: chapter) == nil)
        #expect(SentenceMenu.actions(hasText: false) == [.readFromHere, .bookmark])
        let sentence = ReaderSelection(chapterIndex: 2, range: 0..<3, extent: .sentence)
        #expect(sentence.text(in: chapter) == "前文。")
        #expect(SentenceMenu.actions(hasText: true) == SentenceAction.allCases)
    }

    @Test func spokenTextLeavesPicturesOutAndStaysInTheText() {
        let text = chapter("前文\u{FFFC}后文。").text
        #expect(text.spokenText(0..<6) == "前文后文。")
        #expect(text.spokenText(3..<100) == "后文。")
        #expect(text.spokenText(-5..<2) == "前文")
    }

    // MARK: - Pages by range (reader-ui-23)

    @Test func aPageIsFoundByItsRange() {
        let pagination = Pagination(pages: (0..<50).map { Page(range: ($0 * 100)..<(($0 + 1) * 100)) }, chapterLength: 5_000)
        #expect(pagination.index(of: 0..<100) == 0)
        #expect(pagination.index(of: 4_200..<4_300) == 42)
        #expect(pagination.index(of: 4_900..<5_000) == 49)
        // A range of another layout's page is no page here.
        #expect(pagination.index(of: 4_200..<4_350) == nil)
        #expect(pagination.index(of: 6_000..<6_100) == nil)
    }
}
