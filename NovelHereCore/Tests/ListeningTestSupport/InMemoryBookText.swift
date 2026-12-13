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

    /// The books whose chapters are held (`holdChapters`), and the `chapter` calls waiting.
    private struct Holds {
        var books: Set<String> = []
        /// For a held book, the first chapter held (`holdChapters(ofBook:from:)`).
        var firstHeld: [String: Int] = [:]
        var waiting: [Int: (bookID: String, urgency: ChapterUrgency, resume: CheckedContinuation<Bool, Never>)] = [:]
        /// Calls canceled before they were listed.
        var canceled: Set<Int> = []
        /// How urgent each call was that was canceled while it waited.
        var left: [ChapterUrgency] = []
        var lastCall = 0
    }

    private let books = Mutex<[String: Book]>([:])
    private let holds = Mutex(Holds())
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
        return TextReplacer(rules: book.rules, bookID: bookID).apply(to: book.chapters[index])
    }

    /// From now on `chapter` waits for this book, as `BookLibrary`'s does while the book's
    /// text replacements are being applied (decision 121: without a time limit), until
    /// `releaseChapters`; a call whose task is canceled meanwhile throws
    /// `.replacementsUnfinished` at once.
    ///
    /// `first`: only the chapters from this one on wait (a rule that is slow on a later
    /// chapter and not on the ones before it).
    public func holdChapters(ofBook bookID: String, from first: Int = 0) {
        holds.withLock {
            $0.books.insert(bookID)
            $0.firstHeld[bookID] = first
        }
    }

    /// Ends `holdChapters`: the calls waiting return their chapters.
    public func releaseChapters(ofBook bookID: String) {
        let waiting = holds.withLock { holds in
            holds.books.remove(bookID)
            holds.firstHeld[bookID] = nil
            let waiting = holds.waiting.filter { $0.value.bookID == bookID }
            for call in waiting.keys { holds.waiting[call] = nil }
            return waiting
        }
        for call in waiting.values { call.resume.resume(returning: true) }
    }

    /// The `chapter` calls waiting now (`holdChapters`).
    public var heldChapterCalls: Int { holds.withLock { $0.waiting.count } }

    /// How urgent each of the `chapter` calls waiting now said it is, the least first.
    public var heldChapterUrgencies: [ChapterUrgency] { holds.withLock { $0.waiting.values.map(\.urgency).sorted() } }

    /// How urgent each `chapter` call said it is that was canceled while it waited
    /// (`holdChapters`), in the order they left. `BookLibrary` gives up the making of a
    /// chapter when the last request for it leaves.
    public var leftChapterUrgencies: [ChapterUrgency] { holds.withLock { $0.left } }

    /// Waits while the book's chapters are held; false when the caller's task was canceled.
    private func waitWhileHeld(bookID: String, index: Int, urgency: ChapterUrgency) async -> Bool {
        let call = holds.withLock { holds in
            holds.lastCall += 1
            return holds.lastCall
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let answer: Bool? = holds.withLock { holds in
                    if holds.canceled.remove(call) != nil { return false }
                    guard holds.books.contains(bookID), index >= holds.firstHeld[bookID] ?? 0 else { return true }
                    holds.waiting[call] = (bookID, urgency, continuation)
                    return nil
                }
                if let answer { continuation.resume(returning: answer) }
            }
        } onCancel: {
            let waiting = holds.withLock { holds in
                let waiting = holds.waiting.removeValue(forKey: call)
                if let waiting { holds.left.append(waiting.urgency) } else { holds.canceled.insert(call) }
                return waiting
            }
            waiting?.resume.resume(returning: false)
        }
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
        try await chapter(bookID: bookID, index: index, urgency: .interactive)
    }

    public func chapter(bookID: String, index: Int, urgency: ChapterUrgency) async throws(BookTextError) -> PreparedChapter {
        guard await waitWhileHeld(bookID: bookID, index: index, urgency: urgency) else { throw .replacementsUnfinished }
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
