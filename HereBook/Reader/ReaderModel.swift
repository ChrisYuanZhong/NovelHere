import BookLibrary
import CoreModel
import Foundation
import Listening
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Observation
import Storage

/// The reader's state (PLAN 4.5 first listening build, 6.11): which chapter is on screen,
/// reading it off the main actor and setting it in the text view, the reading position
/// (restored on open, saved as the text comes to rest and on close), and the chapter
/// moves of the controls. Listening from the reader is in `ReaderModel+Listening`.
@Observable
final class ReaderModel {
    enum Phase: Equatable {
        /// The first chapter is being read.
        case opening
        case reading
        /// The reading position or a chapter could not be read (worded by Shared).
        case failed(String)
    }

    let bookID: String
    private(set) var phase = Phase.opening
    /// The chapter on screen.
    private(set) var chapterIndex = 0
    private(set) var chapterTitle = ""
    /// A chapter on its way to the screen; the one before stays there meanwhile.
    private(set) var loadingChapter: Int?
    var isChromeVisible = false
    /// The text keeps the sentence being read aloud in view.
    var isFollowing = false
    /// The sentence being read aloud in this book, as last received.
    var listening: ListeningMark?
    var playbackError: PlaybackError?

    @ObservationIgnored let app: AppModel
    @ObservationIgnored weak var textView: ReaderTextView?
    @ObservationIgnored private var style: ChapterStyle?
    /// A chapter read before the text view existed.
    @ObservationIgnored private var waitingText: (text: NSAttributedString, placement: ReaderTextView.Placement)?
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// The sentences of the chapter on screen, for the long-press; nil until read.
    @ObservationIgnored private(set) var sentences: PreparedChapter?

    init(bookID: String, app: AppModel) {
        self.bookID = bookID
        self.app = app
    }

    var book: BookRecord? { app.books.first { $0.id == bookID } }
    var chapterCount: Int { book?.chapterCount ?? 0 }

    /// Where the reader is: the chapter on screen at its top line.
    var currentPosition: TextPosition {
        TextPosition(chapterIndex: chapterIndex, utf16Offset: textView?.topVisibleOffset ?? 0)
    }

    // MARK: - Opening

    /// The type to set chapters in, at first and after a Dynamic Type change. The first
    /// call opens the book, in a task of its own: the view's changes (its size settling as
    /// the cover comes up) do not cancel the read of the reading position.
    func setStyle(_ style: ChapterStyle) {
        guard style != self.style else { return }
        let isFirst = self.style == nil
        self.style = style
        if isFirst {
            Task { await open() }
        } else if phase == .reading {
            load(chapter: chapterIndex, at: .top(currentPosition.utf16Offset))
        }
    }

    /// At the sentence being read aloud when this book is playing (the reader follows it),
    /// else at the stored reading position, else at the start.
    private func open() async {
        listening = ListeningMark(app.nowPlaying, bookID: bookID)
        if let listening {
            isFollowing = true
            load(chapter: listening.chapterIndex, at: .revealing(listening.range))
            return
        }
        do throws(StorageError) {
            // Not read, the stored position stays: the reader does not start at the
            // beginning and write that over it.
            let saved = try await app.services.readingPosition(bookID: bookID)
            let place = saved ?? TextPosition(chapterIndex: 0)
            load(chapter: place.chapterIndex, at: .top(place.utf16Offset))
        } catch {
            phase = .failed(error.message)
        }
    }

    func attach(_ view: ReaderTextView) {
        textView = view
        view.reader = self
        guard let waiting = waitingText else { return }
        waitingText = nil
        view.show(waiting.text, at: waiting.placement)
        paintListening()
    }

    // MARK: - Chapters

    /// Reads the chapter and its images off the main actor, then shows it at `placement`.
    /// A newer request cancels this one.
    func load(chapter index: Int, at placement: ReaderTextView.Placement) {
        guard let style else { return }
        loading?.cancel()
        loadingChapter = index
        let library = app.services.library
        let bookID = bookID
        loading = Task {
            do throws(BookTextError) {
                let content = try await library.displayChapter(bookID: bookID, index: index)
                let text = await ChapterRenderer.render(content, bookID: bookID, library: library, style: style)
                guard !Task.isCancelled else { return }
                show(text, chapter: index, title: content.title, at: placement)
                loadingChapter = nil
                let prepared = try? await library.chapter(bookID: bookID, index: index)
                if !Task.isCancelled { sentences = prepared }
            } catch {
                guard !Task.isCancelled else { return }
                loadingChapter = nil
                phase = .failed(error.message)
            }
        }
    }

    private func show(_ text: NSAttributedString, chapter: Int, title: String, at placement: ReaderTextView.Placement) {
        chapterIndex = chapter
        chapterTitle = title
        sentences = nil
        phase = .reading
        guard let textView else {
            waitingText = (text, placement)
            return
        }
        textView.show(text, at: placement)
        paintListening()
    }

    func goToChapter(_ index: Int) {
        guard (0..<chapterCount).contains(index) else { return }
        stopFollowing()
        load(chapter: index, at: .top(0))
    }

    /// A table-of-contents entry.
    func go(to position: TextPosition) {
        stopFollowing()
        if position.chapterIndex == chapterIndex, loadingChapter == nil, let textView {
            textView.jump(to: .top(position.utf16Offset))
        } else {
            load(chapter: position.chapterIndex, at: .top(position.utf16Offset))
        }
    }

    // MARK: - Reading position

    /// Hands the top line to the facade, which coalesces the writes (`saveReadingPosition`).
    func saveReadingPosition(top offset: Int) {
        guard phase == .reading else { return }
        let position = TextPosition(chapterIndex: chapterIndex, utf16Offset: offset)
        let services = app.services
        let bookID = bookID
        Task { await services.saveReadingPosition(position, bookID: bookID) }
    }

    /// The scene is going away or the reader closes.
    func saveNow() {
        guard let textView else { return }
        saveReadingPosition(top: textView.topVisibleOffset)
    }

    func close() {
        saveNow()
        loading?.cancel()
        app.closeReader()
    }
}
