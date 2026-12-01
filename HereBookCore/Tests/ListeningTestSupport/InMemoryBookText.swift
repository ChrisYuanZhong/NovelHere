import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import TTSPlanning

/// A `BookTextSource` over chapters held in memory, for the tests of the scheduler, the
/// coordinator and the facade. Chapters are prepared the way `BookLibrary` prepares them
/// (`PreparedChapter.init`), so a test sees the same sentences the app would.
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

    /// Replaces a book's rules and sends `.rulesChanged`.
    public func setRules(_ rules: [ReplacementRule], bookID: String) {
        books.withLock { $0[bookID]?.rules = rules }
        broadcaster.yield(.rulesChanged(bookID: bookID))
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
            bookID: bookID, index: index, content: book.chapters[index], textHash: book.outline.chapters[index].textHash,
            pipeline: PreparedChapter.pipeline(rules: book.rules, bookID: bookID))
    }

    public func changes() async -> AsyncStream<BookTextChange> {
        broadcaster.subscribe()
    }
}
