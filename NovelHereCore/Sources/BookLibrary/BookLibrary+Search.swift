import CoreModel
import Foundation
import ListeningShared

/// One place a search found (PLAN 2 Reader "in-book search", 10 TOC / bookmarks / search).
public struct SearchHit: Sendable, Equatable {
    public var chapterIndex: Int
    public var chapterTitle: String
    /// UTF-16 offsets into the chapter's SHOWN text (the text with the book's text
    /// replacements applied, decision 121): what the reader marks. They are for the screen
    /// only and go stale when the shown text changes (`BookTextChange.textChanged`); a hit
    /// is never persisted.
    public var utf16Range: Range<Int>
    /// About 20 characters each side of the match, on one line, cut between whole words
    /// (in Han, kana, Thai and the other scripts written without spaces, the words of the
    /// system's word segmentation), a paragraph break shown as " · " (nothing after CJK
    /// punctuation), "…" where the text goes on (`TextSearch.snippet`).
    public var snippet: String
    /// Where the match is in `snippet`, UTF-16 offsets.
    public var snippetMatch: Range<Int>

    public init(chapterIndex: Int, chapterTitle: String, utf16Range: Range<Int>, snippet: String, snippetMatch: Range<Int>) {
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.utf16Range = utf16Range
        self.snippet = snippet
        self.snippetMatch = snippetMatch
    }

    /// The match's start, where the reader goes.
    public var position: TextPosition {
        TextPosition(chapterIndex: chapterIndex, utf16Offset: utf16Range.lowerBound)
    }
}

/// How a search stream ends other than by finishing.
public enum BookSearchError: Error, Equatable, Sendable {
    /// `BookLibrary.searchHitLimit` hits were delivered and the search stopped there: there
    /// may be more. Not a failure; the reader says the list is cut short.
    case hitLimitReached(limit: Int)
    /// The book's text could not be read (`BookTextError`).
    case text(BookTextError)
}

extension BookLibrary {
    /// The most hits one search delivers.
    public static let searchHitLimit = 1_000

    /// Searches the book's shown text (decision 121: what the reader shows, replacements
    /// applied) for `query` (`TextSearch`: Latin letters and digits
    /// whatever their case and width, everything else as typed), chapter by chapter in
    /// order, off the actor: each chapter's text is read on the actor, searched outside it,
    /// so playback's chapter requests are answered meanwhile. A chapter the search has to
    /// replace is not kept (`searchedChapter`), so a search of the whole book does not push
    /// the chapters the reader shows out of the library's memory.
    ///
    /// The stream delivers each chapter's hits as that chapter is searched and finishes
    /// after the last chapter. After `searchHitLimit` hits it ends with
    /// `BookSearchError.hitLimitReached`; a book whose text cannot be read ends it with
    /// `.text`. A query of white space finds nothing. When the reader stops reading the
    /// stream (cancels its task, or drops it), the search stops before the next chapter.
    public nonisolated func search(bookID: String, query: String) -> AsyncThrowingStream<SearchHit, Error> {
        Self.searchStream(
            query: query, outline: { () async throws(BookTextError) -> BookOutline in try await self.outline(bookID: bookID) },
            chapter: { (index: Int) async throws(BookTextError) -> ShownChapter in
                try await self.searchedChapter(bookID: bookID, index: index)
            })
    }

    /// `search` over any source of chapters (tests pace the reads).
    static func searchStream(
        query: String, outline: @escaping @Sendable () async throws(BookTextError) -> BookOutline,
        chapter: @escaping @Sendable (Int) async throws(BookTextError) -> ShownChapter
    ) -> AsyncThrowingStream<SearchHit, Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: SearchHit.self, throwing: Error.self)
        guard let search = TextSearch(query: query) else {
            continuation.finish()
            return stream
        }
        let task = Task.detached {
            do throws(BookSearchError) {
                try await run(search, outline: outline, chapter: chapter, into: continuation)
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    private static func run(
        _ search: TextSearch, outline: @Sendable () async throws(BookTextError) -> BookOutline,
        chapter read: @Sendable (Int) async throws(BookTextError) -> ShownChapter,
        into continuation: AsyncThrowingStream<SearchHit, Error>.Continuation
    ) async throws(BookSearchError) {
        let book: BookOutline
        do throws(BookTextError) {
            book = try await outline()
        } catch {
            throw .text(error)
        }
        var delivered = 0
        let words = WordSegmenter()
        for chapter in book.chapters {
            if Task.isCancelled { return }
            let content: ShownChapter
            do throws(BookTextError) {
                content = try await read(chapter.index)
            } catch {
                throw .text(error)
            }
            let units = Array(content.content.text.utf16)
            for match in search.matches(in: units, limit: searchHitLimit - delivered) {
                let snippet = TextSearch.snippet(of: match, in: units, words: words)
                let position = TextPosition(chapterIndex: chapter.index, utf16Offset: content.offsets.stored(fromShown: match.lowerBound))
                let title = book.pdfNavigation.map { $0.entry(at: position)?.title ?? "" } ?? chapter.title
                continuation.yield(SearchHit(
                    chapterIndex: chapter.index, chapterTitle: title, utf16Range: match,
                    snippet: snippet.text, snippetMatch: snippet.match))
                delivered += 1
            }
            if delivered == searchHitLimit { throw .hitLimitReached(limit: searchHitLimit) }
        }
    }
}
