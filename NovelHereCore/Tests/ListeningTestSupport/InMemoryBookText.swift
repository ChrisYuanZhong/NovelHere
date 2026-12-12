import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import TTSPlanning

/// A `BookTextSource` over chapters held in memory, for the tests of the scheduler, the
/// coordinator and the facade. The chapters given are the STORED ones; they are prepared
/// the way `BookLibrary` prepares them (`PreparedChapter.init(bookID:index:stored:textHash:rules:)`:
/// the book's text replacements, the split, the pronunciations; decision 121), so a test
/// sees the same sentences, stored ranges and map the app would. The outline and the chapter
/// hashes are those of the stored text, whatever the rules.
public final class InMemoryBookText: BookTextSource {
    private struct Book {
        var outline: BookOutline
        var chapters: [ChapterContent]
        var rules: [ReplacementRule]
    }

    private let books = Mutex<[String: Book]>([:])
    private let broadcaster = StreamBroadcaster<BookTextChange>()

    public init() {}

    /// Adds or replaces a book. Chapter text hashes are `StableHash.sha256Hex` of the UTF-8
    /// text, as `ChapterRecord.init(bookID:index:content:byteOffset:)` makes them.
    public func add(
        bookID: String, metadata: BookMetadata, chapters: [ChapterContent], rules: [ReplacementRule] = [],
        format: BookFormat = .txt
    ) {
        let outlines = chapters.enumerated().map { index, content in
            ChapterOutline(
                index: index, title: content.title, utf16Length: content.text.utf16.count,
                textHash: StableHash.sha256Hex(Data(content.text.utf8)), isFrontMatter: content.isFrontMatter)
        }
        let outline = BookOutline(bookID: bookID, metadata: metadata, format: format, toc: [], chapters: outlines)
        books.withLock { $0[bookID] = Book(outline: outline, chapters: chapters, rules: rules) }
    }

    /// Replaces a book's rules and sends what `BookLibrary.rulesChanged` would for the book
    /// (`RuleDifference`): `.textChanged` when its text rules in effect differ, so that its
    /// shown text and sentences may; otherwise `.rulesChanged`, also when nothing in effect
    /// changed (a test that sets rules expects to be told).
    public func setRules(_ rules: [ReplacementRule], bookID: String) {
        let old = books.withLock { books in
            let old = books[bookID]?.rules ?? []
            books[bookID]?.rules = rules
            return old
        }
        switch RuleDifference.kind(old: old, new: rules, bookID: bookID) {
        case .text: broadcaster.yield(.textChanged(bookID: bookID))
        case .speech, nil: broadcaster.yield(.rulesChanged(bookID: bookID))
        }
    }

    /// One chapter as the reader would show it under the book's rules, with its map to the
    /// stored text: what `BookLibrary.shownChapter` serves.
    public func shownChapter(bookID: String, index: Int) throws(BookTextError) -> ShownChapter {
        guard let book = books.withLock({ $0[bookID] }) else { throw .unknownBook }
        guard book.chapters.indices.contains(index) else { throw .chapterOutOfRange(index) }
        return TextReplacer(rules: book.rules, bookID: bookID).apply(to: book.chapters[index]).chapter
    }

    /// Removes a book and sends `.bookRemoved`.
    public func remove(bookID: String) {
        books.withLock { _ = $0.removeValue(forKey: bookID) }
        broadcaster.yield(.bookRemoved(bookID: bookID))
    }

    public func outline(bookID: String) async throws(BookTextError) -> BookOutline {
        guard let book = books.withLock({ $0[bookID] }) else { throw .unknownBook }
        return book.outline
    }

    public func chapter(bookID: String, index: Int) async throws(BookTextError) -> PreparedChapter {
        guard let book = books.withLock({ $0[bookID] }) else { throw .unknownBook }
        guard book.chapters.indices.contains(index) else { throw .chapterOutOfRange(index) }
        return PreparedChapter(
            bookID: bookID, index: index, stored: book.chapters[index], textHash: book.outline.chapters[index].textHash,
            rules: book.rules)
    }

    public func changes() async -> AsyncStream<BookTextChange> {
        broadcaster.subscribe()
    }
}
