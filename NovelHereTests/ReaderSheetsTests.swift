import CoreModel
import Foundation
import Testing
@testable import NovelHere

/// The reader's sheets: theme swatches keep their identity while edited (reader-ui-6), a
/// failed search can be searched again (reader-ui-8), and a bookmark's snippet
/// (reader-ui-15).
struct ReaderSheetsTests {
    // MARK: - Swatches (reader-ui-6)

    @Test func aUserThemeIsTheSameSwatchWhateverItsColors() {
        let id = UUID()
        let before = ReaderTheme.user(UserTheme(id: id, name: "Mine", page: .color(ReaderColor(hex: 0xF0E0C0))))
        let dragged = ReaderTheme.user(UserTheme(id: id, name: "Mine", page: .color(ReaderColor(hex: 0x203040))))
        #expect(before != dragged)
        #expect(before.swatchID == dragged.swatchID)
        let another = ReaderTheme.user(UserTheme(name: "Mine", page: .color(ReaderColor(hex: 0xF0E0C0))))
        #expect(another.swatchID != before.swatchID)
        #expect(ReaderTheme.paper.swatchID == ReaderTheme.paper.swatchID)
        #expect(ReaderTheme.paper.swatchID != ReaderTheme.dark.swatchID)
    }

    // MARK: - Search (reader-ui-8)

    @Test func searchAfterAFailureSearchesAgain() {
        #expect(!BookSearch.Status.failed("Couldn't Search the Book").keepsOnSubmit)
        #expect(!BookSearch.Status.idle.keepsOnSubmit)
        #expect(BookSearch.Status.searching.keepsOnSubmit)
        #expect(BookSearch.Status.finished.keepsOnSubmit)
        #expect(BookSearch.Status.capped(limit: 1_000).keepsOnSubmit)
    }

    // MARK: - Bookmark snippets (reader-ui-15)

    @Test func aSnippetIsTheTextAtTheMarkOnOneLine() {
        let text = "第一段。\n第二段\u{FFFC}的文字。"
        #expect(BookmarkRow.snippet(of: text, at: 0) == "第一段。 第二段的文字。")
        #expect(BookmarkRow.snippet(of: text, at: 5) == "第二段的文字。")
        #expect(BookmarkRow.snippet(of: text, at: 1_000) == "")
        #expect(BookmarkRow.snippet(of: text, at: -3) == "第一段。 第二段的文字。")
    }

    @Test func aLongSnippetGoesOnWithoutHalfAPair() {
        let long = String(repeating: "文", count: 200)
        #expect(BookmarkRow.snippet(of: long, at: 10) == String(repeating: "文", count: BookmarkRow.snippetUnits) + "…")
        // A surrogate pair across the snippet's end is kept whole.
        let pairs = String(repeating: "a", count: BookmarkRow.snippetUnits - 1) + "😀" + "tail"
        let snippet = BookmarkRow.snippet(of: pairs, at: 0)
        #expect(snippet == String(repeating: "a", count: BookmarkRow.snippetUnits - 1) + "😀…")
    }
}
