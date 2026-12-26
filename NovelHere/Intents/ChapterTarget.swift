import BookLibrary
import CoreModel
import Foundation
import Listening
import ListeningCoordinator
import ListeningShared

/// Where PLAN 8's `GoToChapter` goes: the chapter entity's book and chapter, or the
/// chapter of that number in the book open for listening. The number is the one the
/// chapter's title gives (`ChapterNaming`: 1 is 第1章, wherever the cover and front matter
/// put it among the book's files).
nonisolated struct ChapterTarget: Equatable {
    var bookID: String
    var index: Int
    var offset = 0

    /// Nil when neither a chapter nor a number is given (the intent asks for one).
    /// - Parameter openBookTitles: the chapter titles of the open book, in order; read only
    ///   for a number (`entries(ofOpenBookIn:)`).
    /// - Throws: `.playback(.noBookOpen)` for a number with no book open;
    ///   `.chapterNotFound` for a number no chapter of the open book has.
    init?(
        chapter: (bookID: String, index: Int)?, number: Int?, openBookID: String?, openBookTitles: [String]
    ) throws(IntentFailure) {
        if let chapter {
            bookID = chapter.bookID
            index = chapter.index
        } else if let number {
            guard let openBookID else { throw .playback(.noBookOpen) }
            guard let index = ChapterNaming.index(ofNumber: number, titles: openBookTitles) else {
                throw .chapterNotFound
            }
            bookID = openBookID
            self.index = index
        } else {
            return nil
        }
    }

    /// The chapter titles of the book open for listening, in order; none with no book open.
    @MainActor
    static func entries(ofOpenBookIn services: NovelHereServices) async throws(IntentFailure) -> [TOCEntry] {
        guard let bookID = services.coordinator.snapshot.book?.bookID else { return [] }
        do throws(BookTextError) {
            let outline = try await services.library.outline(bookID: bookID)
            return outline.pdfNavigation?.entries ?? outline.chapters.map { TOCEntry(title: $0.title, chapterIndex: $0.index) }
        } catch {
            throw .playback(.bookUnavailable(error))
        }
    }

    /// Goes there. In the open book this is a seek to the chapter's start, which keeps
    /// playing if it was; another book is opened there (paused, as an open always is) and
    /// played if the book before it was heard.
    @MainActor
    func go(_ services: NovelHereServices) async throws(IntentFailure) {
        let coordinator = services.coordinator
        let snapshot = coordinator.snapshot
        if snapshot.book?.bookID == bookID {
            let start = TextPosition(chapterIndex: index, utf16Offset: offset)
            try await IntentFailure.command { () async throws(PlaybackError) in try await coordinator.seek(to: start) }
            return
        }
        let wasAudible = AppModel.isAudible(snapshot.state)
        let bookID = bookID
        let start = TextPosition(chapterIndex: index, utf16Offset: offset)
        try await IntentFailure.command { () async throws(PlaybackError) in
            try await coordinator.open(bookID: bookID, at: .text(start))
            if wasAudible { try await coordinator.play() }
        }
    }
}
