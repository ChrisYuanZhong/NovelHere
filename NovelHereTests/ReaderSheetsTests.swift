import BookLibrary
import CoreModel
import Foundation
import ListeningShared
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

    private static func hit(_ chapter: Int, at offset: Int = 0) -> SearchHit {
        SearchHit(chapterIndex: chapter, chapterTitle: "", utf16Range: offset..<(offset + 1), snippet: "a", snippetMatch: 0..<1)
    }

    private static func stream(_ hits: [SearchHit], error: BookSearchError? = nil) -> AsyncThrowingStream<SearchHit, Error> {
        AsyncThrowingStream { continuation in
            for hit in hits { continuation.yield(hit) }
            continuation.finish(throwing: error)
        }
    }

    /// Typing on must not blink the list empty: a new search's first hits, or its end with
    /// none, take the earlier results away.
    @Test(arguments: [nil, BookSearchError.text(.unknownBook)])
    func earlierResultsStayUntilTheNewSearchHasItsOwn(error: BookSearchError?) async {
        let search = BookSearch()
        await search.run("a", hits: Self.stream([Self.hit(1), Self.hit(2)]))
        #expect(search.chapters.map(\.chapterIndex) == [1, 2])
        #expect(search.hitCount == 2)
        #expect(search.status == .finished)

        // The stream is asked for its first hit once the search is under way.
        var next: SearchHit? = Self.hit(3)
        await search.run("ab", hits: AsyncThrowingStream { @MainActor in
            defer { next = nil }
            if next != nil {
                #expect(search.status == .searching)
                #expect(search.chapters.map(\.chapterIndex) == [1, 2])
                #expect(search.hitCount == 2)
            }
            return next
        })
        #expect(search.chapters.map(\.chapterIndex) == [3])
        #expect(search.hitCount == 1)
        #expect(search.resultsShown == 2)

        await search.run("abc", hits: Self.stream([], error: error))
        #expect(search.chapters.isEmpty)
        #expect(search.hitCount == 0)
        #expect(search.searchesEnded == 3)
    }

    /// The limit's notice belongs to the results shown: it stays over the earlier ones and
    /// goes with them.
    @Test func theLimitsNoticeStaysAsLongAsItsResults() async {
        let search = BookSearch()
        await search.run("a", hits: Self.stream([Self.hit(1)], error: .hitLimitReached(limit: 1)))
        #expect(search.status == .capped(limit: 1))
        #expect(search.resultsLimit == 1)

        var next: SearchHit? = Self.hit(2)
        await search.run("ab", hits: AsyncThrowingStream { @MainActor in
            defer { next = nil }
            if next != nil { #expect(search.resultsLimit == 1) }
            return next
        })
        #expect(search.chapters.map(\.chapterIndex) == [2])
        #expect(search.resultsLimit == nil)

        await search.run("a", hits: Self.stream([Self.hit(1)], error: .hitLimitReached(limit: 1)))
        await search.run("abc", hits: Self.stream([]))
        #expect(search.resultsLimit == nil)
    }

    /// Hits of a text the reader no longer shows go at once: their offsets are another text's.
    @Test func staleResultsGoAsTheSearchIsRunAgain() async {
        let search = BookSearch()
        search.readerTextChanged(to: 1)
        await search.run("a", hits: Self.stream([Self.hit(1)]))
        search.readerTextChanged(to: 2)
        await search.run("a", hits: AsyncThrowingStream { @MainActor in
            #expect(search.status == .searching)
            #expect(search.chapters.isEmpty)
            #expect(search.hitCount == 0)
            return nil
        })
        #expect(!search.isStale)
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
