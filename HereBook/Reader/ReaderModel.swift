import BookLibrary
import CoreModel
import Foundation
import Listening
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Observation
import OSLog
import ReaderLayout
import Storage
import UIKit

/// The reader's state (PLAN 4.5, 6.11), apart from what shows the text (`ReaderSurface`: the
/// pages, or the scrolling text): where the reader is (restored on open, saved as the text
/// comes to rest and on close), the chapter on screen, the controls' chapter moves, the type
/// it sets text in and the theme's page, the book's bookmarks, and the chapters read for the
/// surface (`texts`). Listening from the reader is in `ReaderModel+Listening`, what the surface
/// reports in `ReaderModel+Surface`, and what the sheets may use is `ReaderNavigating`.
@Observable
final class ReaderModel {
    enum Phase: Equatable {
        /// The first text is being read.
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
    var isChromeVisible = false
    /// The sentence where listening is in this book, as last received: read aloud, or where
    /// it resumes (`ListeningMark.shown`).
    var listening: ListeningMark?
    /// Some of the listening sentence is on screen (in the readable band: not only under the
    /// Dynamic Island, the home indicator or the bars shown), as the surface last reported it
    /// while reading (requests-6 decisions 47, 54); true with no sentence, no surface, or
    /// before the text first comes to rest. Back to Listening Position shows while it is
    /// false. Set only when it changes (`updateListeningOnScreen`): a scroll frame that
    /// changes nothing renders nothing.
    private(set) var listeningOnScreen = true
    /// Back to Listening Position's reveal would move the text (`ReaderSurface.revealMoves`),
    /// asked while the sentence is off screen; true otherwise. The button shows only while it
    /// would (requests-10): never as a control that does nothing.
    private(set) var returnMovesText = true
    /// Where listening stopped in this book while another book, or none, is open for
    /// listening: read from storage when the reader opened, then the last sentence the
    /// coordinator showed here (`ListeningMark.shown`'s `stored`).
    private(set) var storedListening: ListeningMark?
    var playbackError: PlaybackError?
    /// A selection to look up (查询), presented by the page.
    var lookUpTerm: LookUpTerm?
    /// The book's bookmarks, found again by their chapters' text (`HereBookServices.bookmarks`).
    private(set) var bookmarks: [Bookmark] = []
    /// The first and last character on screen when the text last came to rest.
    private(set) var visibleOffsets: ClosedRange<Int>?

    @ObservationIgnored let app: AppModel
    /// The chapters set for the surface.
    @ObservationIgnored let texts: ChapterTextLoader
    @ObservationIgnored private(set) weak var surface: (any ReaderSurface)?
    @ObservationIgnored private(set) var style: ReaderTextStyle?
    /// Where the reader is: where the book opened, then wherever the text last came to
    /// rest. Nil until the book opens; the surface starts here.
    @ObservationIgnored private(set) var place: TextPosition?
    /// The book opens at the listening sentence: the first `showPlace` brings it into view
    /// (an explicit reveal) instead of showing `place`.
    @ObservationIgnored var revealNext = false
    /// The user's hands on the reading surface: read-along's holds (requests-6 decision 48).
    @ObservationIgnored var touch = SurfaceTouch()
    /// Whether the text follows the voice (requests-10, decision 64; `ReaderModel+Listening`).
    @ObservationIgnored var readAlong = ReadAlong()
    /// The reader's player sheet's frame on screen, in window points, while it is up
    /// (`ReaderModel+PlayerSheet`): the surfaces end the readable band at its top while it
    /// covers part of the text (`SheetCover`). Not observed: a report renders nothing.
    @ObservationIgnored var playerSheetFrame: CGRect?
    /// The headphones asked for the sentence to come above the player sheet once it settles
    /// (`playerWillOpen`, `PlayerRevealTiming`), and the wait that makes it.
    @ObservationIgnored var playerReveal = PlayerRevealTiming()
    @ObservationIgnored var playerRevealTask: Task<Void, Never>?
    @ObservationIgnored private var following: Task<Void, Never>?
    /// The theme on the page, its picture once read, and the read.
    @ObservationIgnored private var shownTheme: ReaderTheme?
    @ObservationIgnored private var picture: UIImage?
    @ObservationIgnored private var pictureLoad: Task<Void, Never>?
    /// The theme's picture was let go in the background (`releaseMemory`).
    @ObservationIgnored private var isPictureReleased = false
    /// What lies over the text (`ReaderPage`), for the surface.
    @ObservationIgnored private(set) var chrome = ReaderChrome()
    /// When the reader was made, which is when the book was tapped (the route that makes it
    /// is set by the tap): the first text's time on screen is counted from here.
    @ObservationIgnored private let createdAt = ContinuousClock.now

    // MARK: Scrubbing (`ReaderModel+Scrub`, design.md §1.8)

    // Set only by ReaderModel+Scrub (an extension in another file cannot reach a private
    // setter). Each is read by as few views as possible: a touch event re-renders the track.

    /// The scrub's working state (the tracker, the finger, the bar): not observed.
    @ObservationIgnored var scrubSession: ScrubSession?
    /// When the scrubbing finger last moved (`CACurrentMediaTime`): the paged surface
    /// animates a page step that waited for a turn only while the finger still moves
    /// (requests-5 decision 45). Not observed.
    @ObservationIgnored var scrubFingerMoved: CFTimeInterval = 0
    /// A finger is scrubbing the chapter: changes twice per scrub (`ReaderPage`,
    /// `ReaderBottomBar`).
    var isScrubbing = false
    /// The scrubber's haptics trigger (`ReaderBottomBar` only).
    var scrubFeedback = ScrubFeedback()
    /// The dot, the label and their accessibility value (`ScrubTrackView` only).
    var scrubDisplay: ScrubDisplay?
    /// Where the text is in the chapter on screen, as of the last rest or report: the value
    /// of VoiceOver's "Position in Chapter" item.
    var chapterSpan: ScrubSpan?
    #if DEBUG
        /// When the controls were last asked to show, until the bottom bar is laid out (the
        /// "Bottom bar shown" measure).
        @ObservationIgnored var controlsShowRequested: ContinuousClock.Instant?
    #endif

    static let logger = Logger(subsystem: "com.chriszhong.HereBook", category: "Reader")

    init(bookID: String, app: AppModel) {
        self.bookID = bookID
        self.app = app
        texts = ChapterTextLoader(bookID: bookID, library: app.services.library)
        #if DEBUG
        Self.logger.debug("Reader model made")
        #endif
    }

    /// However the reader goes (closed, or replaced by another book), the bookmarks'
    /// observation ends with it.
    isolated deinit {
        following?.cancel()
        pictureLoad?.cancel()
        playerRevealTask?.cancel()
        #if DEBUG
        Self.logger.debug("Reader model released")
        #endif
    }

    var book: BookRecord? { app.books.first { $0.id == bookID } }
    var chapterCount: Int { book?.chapterCount ?? 0 }

    /// Where the reader is now (`ReaderSurface.place`).
    var currentPosition: TextPosition {
        surface?.place ?? place ?? TextPosition(chapterIndex: 0)
    }

    // MARK: - Opening

    /// The type to set chapters in, at first and after a change of the appearance or the
    /// screen. The first call opens the book, in a task of its own: the view's changes (its
    /// size settling as the cover comes up) do not cancel the read of the reading position.
    func setStyle(_ style: ReaderTextStyle) {
        guard style != self.style else { return }
        let isFirst = self.style == nil
        self.style = style
        surface?.setStyle(style)
        if isFirst { Task { await open() } }
    }

    /// At the sentence being read aloud when this book is playing; else at its last progress,
    /// the later of its reading and listening positions (requests-5 decision 40,
    /// `ReaderOpening`): at the listening sentence, marked, or at the reading position, with
    /// 回到朗读位置 while the sentence is off screen; else at the start. The bookmarks are
    /// followed from here until the reader closes.
    private func open() async {
        followBookmarks()
        let isOpenHere = app.playing.book?.bookID == bookID
        let mark = ListeningMark.shown(in: app.playing, bookID: bookID, stored: nil)
        if let mark, mark.isActive {
            listening = mark
            revealNext = true
            place = mark.start
        } else {
            let reading: TextPosition?
            do throws(StorageError) {
                // Not read, the stored position stays: the reader does not start at the
                // beginning and write that over it.
                reading = try await app.services.readingPosition(bookID: bookID)
            } catch {
                phase = .failed(error.message)
                return
            }
            // Where listening stopped: the open book's sentence, or the stored position of a
            // book not open for listening (unreadable counts as none: the reader still opens).
            var listeningPlace = mark?.start
            if !isOpenHere { listeningPlace = try? await app.services.listeningPosition(bookID: bookID) }
            let saved = (try? await app.services.savedPositions(bookID: bookID)) ?? BookPositions()
            let opening = ReaderOpening.choose(positions: saved, hasListeningPosition: listeningPlace != nil, isPlaying: false)
            if opening == .listening, let listeningPlace {
                revealNext = true
                place = listeningPlace
            } else {
                place = reading ?? TextPosition(chapterIndex: 0)
            }
            if !isOpenHere, let listeningPlace { Task { await markStoredListening(at: listeningPlace) } }
            // As it is now: the coordinator may have opened the book meanwhile.
            listening = ListeningMark.shown(in: app.playing, bookID: bookID, stored: storedListening)
        }
        rememberListening(listening)
        if let surface { showPlace(on: surface) }
    }

    /// The stored listening position's sentence (the listening side's own sentences, found
    /// in the chapter's text whatever the style it is set in), marked paused. Not over a
    /// sentence the coordinator showed meanwhile. A chapter that cannot be read marks none.
    private func markStoredListening(at position: TextPosition) async {
        guard let range = try? await texts.sentenceRange(chapter: position.chapterIndex, containing: position.utf16Offset),
            storedListening == nil
        else { return }
        storedListening = ListeningMark(chapterIndex: position.chapterIndex, utf16Range: range, isActive: false)
    }

    /// Keeps the last sentence the coordinator showed in this book, for when another book
    /// is opened for listening (`ListeningMark.shown`).
    func rememberListening(_ mark: ListeningMark?) {
        guard let mark, app.playing.book?.bookID == bookID, storedListening != mark.paused else { return }
        storedListening = mark.paused
    }

    private func followBookmarks() {
        let stream = app.services.bookmarks(bookID: bookID)
        following = Task { [weak self] in
            for await list in stream {
                guard let self else { return }
                bookmarks = list
            }
        }
    }

    /// The pages or the scrolling text came on screen: they get the type, the page and the
    /// place. A surface replacing another (the page turn changed between paging and
    /// scrolling) starts at the old one's place now, even before that text came to rest, so
    /// every switch among the page turns keeps the place.
    func attach(_ surface: any ReaderSurface) {
        if let old = self.surface, old !== surface {
            if let live = old.place { place = live }
            touch.surfaceChanged()
        }
        self.surface = surface
        surface.setChrome(chrome)
        if let style { surface.setStyle(style) }
        if let shownTheme { surface.setBackground(shownTheme.palette.background.uiColor, picture: picture) }
        if place != nil { showPlace(on: surface) }
    }

    /// The listening sentence when the book opens there (`revealNext`, once), which the text
    /// then follows (decision 64), else the reader's place: a switch among the page turns
    /// keeps the place.
    private func showPlace(on surface: any ReaderSurface) {
        let reveals = revealNext
        revealNext = false
        if reveals, let listening {
            readAlong.engage()
            surface.reveal(listening, as: .explicit)
        } else if let place {
            surface.show(place, mark: nil)
        }
        surface.paintListening(listening)
    }

    /// Whether some of the listening sentence is on screen now (decision 47), asked of the
    /// surface while reading: as the text moves, comes to rest, or the sentence changes.
    func updateListeningOnScreen() {
        var onScreen = true
        var moves = true
        if phase == .reading, let listening, let surface {
            onScreen = surface.isShowing(listening)
            if !onScreen { moves = surface.revealMoves(listening) }
        }
        if onScreen != listeningOnScreen { listeningOnScreen = onScreen }
        if moves != returnMovesText { returnMovesText = moves }
    }

    /// The theme in effect (the appearance's, or the system's while none is picked) on the
    /// page: its color at once, its picture once read off the main actor.
    func setTheme(_ theme: ReaderTheme) {
        guard theme != shownTheme else { return }
        shownTheme = theme
        isPictureReleased = false
        picture = nil
        pictureLoad?.cancel()
        surface?.setBackground(theme.palette.background.uiColor, picture: nil)
        loadPicture(of: theme)
    }

    private func loadPicture(of theme: ReaderTheme) {
        guard let image = theme.picture, let url = app.services.themeImageURL(image) else { return }
        let palette = theme.palette
        pictureLoad = Task {
            let picture = await Self.picture(at: url, palette: palette)
            guard !Task.isCancelled, shownTheme == theme else { return }
            self.picture = picture
            surface?.setBackground(palette.background.uiColor, picture: picture)
        }
    }

    /// The theme picture decoded for display, under the veil that keeps the theme's text
    /// readable over its brightest or darkest parts (`ThemePictureVeil`).
    @concurrent
    private nonisolated static func picture(at url: URL, palette: ReaderPalette) async -> UIImage? {
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        if let decoded = image.cgImage {
            let veiled = ThemePictureVeil.veiled(decoded, palette: palette)
            if veiled !== decoded { return UIImage(cgImage: veiled) }
        }
        return image.preparingForDisplay() ?? image
    }

    // MARK: - Moving

    /// The bottom bar's Previous / Next Chapter: the user's own move (read-along detaches).
    func goToChapter(_ index: Int) {
        guard (0..<chapterCount).contains(index) else { return }
        userMovedText("chapter")
        surface?.show(TextPosition(chapterIndex: index), mark: nil)
    }

    // MARK: - Reading position

    /// Hands the place to the facade, which coalesces the writes (`saveReadingPosition`).
    func saveReadingPosition(_ position: TextPosition) {
        guard phase == .reading else { return }
        let services = app.services
        let bookID = bookID
        Task { await services.saveReadingPosition(position, bookID: bookID) }
    }

    /// The scene is going away or the reader closes.
    func saveNow() {
        guard let position = surface?.place ?? place else { return }
        saveReadingPosition(position)
    }

    func close() {
        saveNow()
        app.closeReader()
    }

    /// The text came to rest at `place` with `visible` on screen.
    func settled(at place: TextPosition, title: String, visible: ClosedRange<Int>) {
        if phase == .opening {
            let milliseconds = (ContinuousClock.now - createdAt) / .milliseconds(1)
            Self.logger.info("First text on screen: \(milliseconds, format: .fixed(precision: 1)) ms after the reader opened")
        }
        phase = .reading
        self.place = place
        chapterIndex = place.chapterIndex
        chapterTitle = title
        visibleOffsets = visible
        saveReadingPosition(place)
        // Where a play starts while the book has no listening position, from any control
        // (requests-5 decision 38).
        app.services.coordinator.setReadingPlace(place, bookID: bookID)
        #if DEBUG
            ReturnBench.startIfAsked(self)
            startFakePlayerSheetIfAsked()
        #endif
    }

    /// A chapter on its way to the screen could not be read.
    func failed(_ error: BookTextError) {
        phase = .failed(error.message)
    }

    // MARK: - Screen and memory

    /// What lies over the text now (`ReaderPage`).
    func setChrome(_ chrome: ReaderChrome) {
        guard chrome != self.chrome else { return }
        self.chrome = chrome
        surface?.setChrome(chrome)
        // The bars came or went: what they cover is not on screen (requests-6 decision 54).
        updateListeningOnScreen()
    }

    /// Lets go of what can be made again (PLAN 7: "release decoded audio and images" once
    /// paused, a suspended app under 50 MB): the chapters set and pictures decoded, the
    /// surface's pages and chapters off screen, and when the app leaves the screen the
    /// theme's picture too. `memoryReturned` brings back what the next page turn needs.
    func releaseMemory(leavingTheScreen: Bool) {
        texts.releaseMemory()
        surface?.releaseMemory()
        guard leavingTheScreen, let shownTheme, picture != nil || pictureLoad != nil else { return }
        pictureLoad?.cancel()
        pictureLoad = nil
        picture = nil
        isPictureReleased = true
        surface?.setBackground(shownTheme.palette.background.uiColor, picture: nil)
    }

    /// The app is back on screen after `releaseMemory`.
    func memoryReturned() {
        surface?.memoryReturned()
        guard isPictureReleased, let shownTheme else { return }
        isPictureReleased = false
        loadPicture(of: shownTheme)
    }
}

// What the sheets use (`ReaderNavigating`).
extension ReaderModel: ReaderNavigating {
    var appearance: ReaderAppearance { app.readerAppearance }

    func setAppearance(_ appearance: ReaderAppearance) {
        app.setReaderAppearance(appearance)
    }

    /// A jump from the contents, a bookmark or a search hit: the user's own move (read-along
    /// detaches).
    func jump(to position: TextPosition, mark: Range<Int>?) {
        userMovedText("jump")
        // The controls go, so the place jumped to (a page's first line, a marked search
        // hit) is not under the top bar.
        isChromeVisible = false
        surface?.show(position, mark: mark)
    }

    var isBookmarkedHere: Bool {
        !bookmarksOnScreen.isEmpty
    }

    func toggleBookmarkHere() async {
        let onScreen = bookmarksOnScreen
        guard onScreen.isEmpty else {
            for bookmark in onScreen { await app.services.removeBookmark(id: bookmark.id) }
            return
        }
        await addBookmark(at: currentPosition)
    }

    /// A bookmark at `position`. A failure stays off the screen, as other writes' do (PLAN
    /// 11), and goes to the log.
    func addBookmark(at position: TextPosition) async {
        do throws(StorageError) {
            _ = try await app.services.addBookmark(at: position, bookID: bookID)
        } catch {
            Self.logger.error("Add Bookmark failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// The bookmarks between the first and the last character on screen.
    private var bookmarksOnScreen: [Bookmark] {
        guard let visibleOffsets, phase == .reading else { return [] }
        return bookmarks.filter { $0.position.chapterIndex == chapterIndex && visibleOffsets.contains($0.position.utf16Offset) }
    }
}
