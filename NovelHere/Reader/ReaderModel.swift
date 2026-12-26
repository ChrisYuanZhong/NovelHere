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
    private var bookFormatting: BookFormattingPreference
    let isPracticeBook: Bool
    @ObservationIgnored private var practiceSpec: PageSpec?
    private(set) var phase = Phase.opening
    /// The chapter on screen.
    private(set) var chapterIndex = 0
    private var physicalTitle = ""
    private(set) var pdfNavigation: PDFNavigation?
    private var navigationPlace = TextPosition(chapterIndex: 0)
    private var navigationRevision = 0

    var chapterTitle: String {
        pdfNavigation.map { $0.entry(at: navigationPlace)?.title ?? "" } ?? physicalTitle
    }

    func refreshPDFNavigation() async {
        guard book?.format == .pdf else { return }
        navigationRevision += 1
        let revision = navigationRevision
        guard let outline = try? await app.services.library.outline(bookID: bookID),
              revision == navigationRevision, !Task.isCancelled else { return }
        pdfNavigation = outline.pdfNavigation
        (surface as? PagedReaderController)?.current?.updateFooter()
        surfaceSpanChanged(surface?.scrubSpan())
        await app.services.coordinator.updatePDFNavigation(outline)
    }

    func adjacentChapter(_ step: Int) -> TextPosition? {
        if let pdfNavigation { return pdfNavigation.entry(at: navigationPlace, step: step)?.position }
        let index = chapterIndex + step
        return (0..<chapterCount).contains(index) ? TextPosition(chapterIndex: index) : nil
    }

    func stepChapter(_ step: Int) {
        guard let target = adjacentChapter(step) else { return }
        if target.utf16Offset == 0 { goToChapter(target.chapterIndex) }
        else { jump(to: target, isStored: true, mark: nil, keepControls: true) }
    }
    var isChromeVisible = false
    // The pace is a preference, but starting is local to this open book.
    var autoTurning = false
    var canStartAutoTurn: Bool { phase == .reading && !isPlayingHere }
    func toggleAutoTurn() {
        if autoTurning || canStartAutoTurn { autoTurning.toggle() }
    }
    /// The sentence where listening is in this book, as last received: read aloud, or where
    /// it resumes (`ListeningMark.shown`), placed in the text the reader displays
    /// (`ListeningMark.placed`, decision 121): what the surface is given.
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
    /// coordinator showed here (`ListeningMark.shown`'s `stored`); emptied by a Stop
    /// (decision 68).
    private(set) var stored = StoredListening()
    /// Where the sentence listening was at began when it last stopped in this book while this
    /// reader showed it (any Stop in the app: the coordinator tells it, `coordinatorPlayStart`;
    /// not the end of the book), until the user moves the text or audio starts again: every
    /// Play of the book (decision 118) starts there when it starts on the follow line's line
    /// or Play's reveal of it would leave the text where it is, so Stop then Play stays on the
    /// same sentence from any Play (decision 93, `ReaderPlayStart`). A Play that fails keeps
    /// it. In memory only, and a place of the STORED text (decision 121), as the coordinator
    /// hands it and takes it back: Play finds the sentence that holds it in the text shown
    /// (`playStart`), where it is compared with the line on screen. A change of the book's
    /// text drops it: the text was laid out again since.
    @ObservationIgnored var stoppedSentence: TextPosition?
    var playbackError: PlaybackError?
    /// A selection to look up (查询), presented by the page.
    var lookUpTerm: LookUpTerm?
    /// The book's bookmarks, found again by their chapters' text (`NovelHereServices.bookmarks`):
    /// places of the stored text (decision 121).
    private(set) var bookmarks: [Bookmark] = []
    /// The first and last character on screen when the text last came to rest, in the text
    /// shown then; nil once the book's text changed, until the next rest.
    var visibleOffsets: ClosedRange<Int>?
    /// The stored text that screen covers (`ReaderTextRemap.storedSpan`): what the bookmarks
    /// are compared with. No change of the book's text moves it.
    private(set) var visibleStored: ClosedRange<Int>?
    /// Counts the changes of the book's shown text this reader has laid out
    /// (`ReaderModel+TextChange`, decision 121): what a sheet made from the shown text (the
    /// search's hits) is stale once it rises.
    var textVersion = 0
    /// A chapter the reader asked for has waited about a second for the book's text
    /// replacements, and still does (`ChapterTextLoader.isApplyingReplacements`, decision
    /// 121: a rule has no time limit). The page says so, and while the book cannot open for
    /// it the bars show, so the rule can be reached and turned off.
    private(set) var isApplyingReplacements = false
    /// The plays started from this reader that are being carried out (`playOrPause`, Read
    /// from Here; a second tap starts a second one): while one waits for its chapter, the
    /// page says so (`playWaitWord`).
    var playsStarting = 0

    @ObservationIgnored let app: AppModel
    /// The chapters set for the surface.
    @ObservationIgnored let texts: ChapterTextLoader
    @ObservationIgnored private(set) weak var surface: (any ReaderSurface)?
    @ObservationIgnored private(set) var style: ReaderTextStyle?
    /// Where the reader is, in the text it shows: where the book opened, where it was last
    /// sent (a jump, the place after a change of the book's text), then wherever the text
    /// last came to rest. Nil until the book opens; the surface starts here.
    @ObservationIgnored private(set) var place: TextPosition?
    /// The same place in the stored text (decision 121), always set together with `place`
    /// (`setPlace`): what is saved and handed on, and what a change of the book's text is
    /// carried across by.
    @ObservationIgnored private(set) var storedPlace: TextPosition?
    /// The reading progress (decision 68): where the user last moved the text, or where it
    /// followed the voice while heard; not where a paused sentence's reveal put it. Saved at
    /// every rest and handed to Stop, so it is a place of the stored text (decision 121).
    /// Nil until the book opens.
    @ObservationIgnored var progress: ReadingProgressKeeper?
    /// The book opens at the listening sentence: the first `showPlace` brings it into view
    /// (an explicit reveal) instead of showing `place`.
    @ObservationIgnored var revealNext = false
    /// The user's hands on the reading surface: read-along's holds (requests-6 decision 48).
    @ObservationIgnored var touch = SurfaceTouch()
    /// Whether the text follows the voice (requests-10 decision 64, requests-11 decision 73;
    /// `ReaderModel+Listening`).
    @ObservationIgnored var readAlong = ReadAlong()
    /// The reader's player sheet's frame on screen, in window points, while it is up
    /// (`ReaderModel+PlayerSheet`): the surfaces end the readable band at its top while it
    /// covers part of the text (`SheetCover`). Not observed: a report renders nothing.
    @ObservationIgnored var playerSheetFrame: CGRect?
    /// The headphones asked for the sentence to come above the player sheet once it settles
    /// (`playerWillOpen`, `PlayerRevealTiming`), and the wait that makes it.
    @ObservationIgnored var playerReveal = PlayerRevealTiming()
    @ObservationIgnored var playerRevealTask: Task<Void, Never>?
    /// The wait for the readable band to settle after the bars or the player's sheet moved,
    /// or the scrolling text left its strip's top (`playStartMayHaveMoved`).
    @ObservationIgnored var playStartSettleTask: Task<Void, Never>?
    @ObservationIgnored private var following: Task<Void, Never>?
    /// Follows the library's changes of the book's shown text, and the one loop that lays
    /// the reader out again after them (`ReaderModel+TextChange`).
    @ObservationIgnored var textFollowing: Task<Void, Never>?
    @ObservationIgnored var textRefresh: Task<Void, Never>?
    /// The text changed again while the loop ran: it makes one more pass.
    @ObservationIgnored var refreshesAgain = false
    /// Where a page turned to on the old text came to rest after the surface was told of the
    /// new one, in the stored text (`surfaceRestedOnOldText`): the next pass starts there.
    @ObservationIgnored var oldTextRest: TextPosition?
    /// Counts the jumps asked for: one whose chapter's map came after a later jump is dropped.
    @ObservationIgnored private var jumpCount = 0
    /// A jump waiting for its chapter's map, and the opening waiting for the map of the
    /// chapter the book opens in: a later jump cancels both, so that a chapter the reader
    /// was sent away from is no longer waited for (`ChapterTextLoader`: a read nobody waits
    /// for is given up, and no longer said to wait for the book's replacements).
    @ObservationIgnored private var jumpRead: Task<Void, Never>?
    @ObservationIgnored private var openingRead: Task<Result<OffsetMap, BookTextError>, Never>?
    /// Where the book opens, in the stored text, from the moment it is known until the
    /// reader has a place: what the contents sheet opens with while the first chapter still
    /// waits for the book's replacements.
    @ObservationIgnored private var openingPlace: TextPosition?
    /// Counts the changes of the listening sentence: one placed after a later one is dropped
    /// (`ReaderModel+Listening`).
    @ObservationIgnored var markCount = 0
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
    /// A finger is pulling the player out of the bar, or moving the open player in the
    /// pull's panel (decision 82): changes twice per pull (`ReaderPage`).
    var isPullingPlayer = false
    /// A finger holds the bar or the player (scrubbing, pulling): a second finger's tap
    /// opens nothing and shows or hides no bar.
    var isBarHeld: Bool { isScrubbing || isPullingPlayer }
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

    static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Reader")

    init(bookID: String, app: AppModel) {
        self.bookID = bookID
        bookFormatting = BookFormattingPreference(bookID: bookID)
        let identifier = app.books.first { $0.id == bookID }?.metadata.identifier
        isPracticeBook = identifier.map(AppModel.bundledBookIdentifiers.contains) ?? false
        self.app = app
        texts = ChapterTextLoader(bookID: bookID, library: app.services.library)
        texts.replacementWaitChanged = { [weak self] isWaiting in self?.isApplyingReplacements = isWaiting }
        #if DEBUG
        Self.logger.debug("Reader model made")
        #endif
    }

    /// However the reader goes (closed, or replaced by another book), the bookmarks'
    /// observation ends with it.
    isolated deinit {
        texts.stop()
        following?.cancel()
        textFollowing?.cancel()
        textRefresh?.cancel()
        pictureLoad?.cancel()
        playerRevealTask?.cancel()
        playStartSettleTask?.cancel()
        #if DEBUG
        Self.logger.debug("Reader model released")
        #endif
    }

    var book: BookRecord? { app.books.first { $0.id == bookID } }
    var chapterCount: Int { book?.chapterCount ?? 0 }

    /// Where the reader is now (`ReaderSurface.place`), in the text it shows.
    var currentPosition: TextPosition {
        surface?.place ?? place ?? TextPosition(chapterIndex: 0)
    }

    /// Where the reader is now, in the stored text (decision 121): the surface's live place
    /// (mid-fling too) through the map of the chapter it displays, or the stored twin of the
    /// place it was sent to and still stands at (`ReaderTextRemap.storedPlace`). Nil until the
    /// book opens.
    var liveStoredPlace: TextPosition? {
        let live = surface?.place
        let known = place.flatMap { shown in storedPlace.map { (shown: shown, stored: $0) } }
        return ReaderTextRemap.storedPlace(
            live: live, known: known, map: live.flatMap { surface?.shownChapter($0.chapterIndex)?.map })
    }

    /// The reader's place in both texts, set together.
    func setPlace(_ shown: TextPosition, stored: TextPosition) {
        place = shown
        storedPlace = stored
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
        if isFirst && !isPracticeBook { Task { await open() } }
    }

    /// Bundled books wait for the surface's actual safe area and text margins.
    /// Measure before showing anything so skipped chapters never flash or save progress.
    func practiceLayoutReady(_ spec: PageSpec) {
        guard isPracticeBook, phase == .opening else { return }
        let first = practiceSpec == nil
        practiceSpec = spec
        if first { Task { await open() } }
    }

    /// Where a bundled book opens, every time: at its first chapter with a page to turn, so that
    /// the gesture lessons can be practiced there. The owner's choice, not a lost place
    /// (decision 147).
    private func practiceStart() async -> TextPosition {
        // The bundled TOCs list every body chapter, excluding the title page.
        let chapters = book?.toc.map(\.chapterIndex) ?? []
        let fallback = TextPosition(chapterIndex: chapters.first ?? 0)
        let jumps = jumpCount
        scan: while let spec = practiceSpec, let style, jumps == jumpCount {
            let scrolls = appearance.pageTurn.scrolls
            for index in chapters {
                guard jumps == jumpCount, let chapter = try? await texts.chapter(index, style: style) else { return fallback }
                let long = await ReaderOpening.exceedsScreen(chapter.text, in: spec, scrolling: scrolls)
                // A rotation or a style change invalidates the earlier chapters too.
                if spec != practiceSpec || style != self.style || scrolls != appearance.pageTurn.scrolls { continue scan }
                if long { return TextPosition(chapterIndex: index) }
            }
            break
        }
        return fallback
    }

    /// The paused sentence kept for this book (`stored`), as `ListeningMark.shown` takes it.
    var storedListening: ListeningMark? { stored.mark }

    /// Decision 68: at the sentence being read aloud when this book is heard; else, whenever
    /// the book has a listening position, at its listening sentence, marked, wherever it was
    /// read since (`ReaderOpening`), keeping the reading progress where it was read to when
    /// that is the later (`ReadingProgressKeeper`); else at its reading position, nothing
    /// marked; else at the start. The bookmarks and the changes of the book's text are
    /// followed from here until the reader closes. From here every play of this book with no
    /// listening position starts where this reader's Play would (decision 118): the
    /// coordinator asks it (`coordinatorPlayStart`) until another reader shows a book or it
    /// closes (`setReaderBook`); once this model is gone it gives none.
    ///
    /// Every position the facade and the coordinator give is a place of the stored text
    /// (decision 121): it becomes a place of the shown text once its chapter is read, with
    /// that chapter's map (the read the surface then sets the text from).
    private func open() async {
        app.services.coordinator.setReaderPlayStart(
            { [weak self] stoppedAt in await self?.coordinatorPlayStart(stoppedAt: stoppedAt) }, bookID: bookID)
        followBookmarks()
        if book?.format == .pdf { Task { await refreshPDFNavigation() } }
        // Before any chapter is read: no change of the text falls between a read and this.
        followTextChanges(await app.services.library.changes())
        let isOpenHere = app.playing.book?.bookID == bookID
        let mark = ListeningMark.shown(in: app.playing, bookID: bookID, stored: nil)
        let start: TextPosition
        if isPracticeBook {
            let jumps = jumpCount
            start = await practiceStart()
            guard jumps == jumpCount else { return }
            progress = ReadingProgressKeeper(opened: start, keeping: nil)
        } else if let mark, mark.isActive {
            revealNext = true
            start = mark.storedStart
            progress = ReadingProgressKeeper(opened: start, keeping: nil)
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
            let generation = stored.generation
            var listeningPlace = mark?.storedStart
            if !isOpenHere { listeningPlace = try? await app.services.listeningPosition(bookID: bookID) }
            let saved = (try? await app.services.savedPositions(bookID: bookID)) ?? BookPositions()
            let opening = ReaderOpening.choose(
                hasListeningPosition: listeningPlace != nil, isAudible: false, positions: saved, resolvedReading: reading)
            if case .listening(let kept) = opening, let listeningPlace {
                revealNext = true
                start = listeningPlace
                progress = ReadingProgressKeeper(opened: listeningPlace, keeping: kept)
            } else {
                start = reading ?? TextPosition(chapterIndex: 0)
                progress = ReadingProgressKeeper(opened: start, keeping: nil)
            }
            #if DEBUG
                logOpening(opening, listening: listeningPlace)
            #endif
            if !isOpenHere, let listeningPlace {
                Task { await markStoredListening(at: listeningPlace, generation: generation) }
            }
        }
        // Into the text shown: the chapter is read here, and set for the surface from this read.
        // The read waits for the book's replacements, which have no time limit (decision
        // 121): meanwhile the contents sheet can be opened, to turn a rule off or to go
        // elsewhere. A jump made from it is where the reader is; the book's own start is
        // then not shown over it.
        openingPlace = start
        let jumps = jumpCount
        let texts = texts
        // In a task of its own, which a jump cancels (`overtakeWaitingMoves`).
        let reading = Task { () -> Result<OffsetMap, BookTextError> in
            do throws(BookTextError) {
                return .success(try await texts.offsets(chapter: start.chapterIndex))
            } catch {
                return .failure(error)
            }
        }
        openingRead = reading
        defer {
            openingPlace = nil
            openingRead = nil
        }
        let map: OffsetMap?
        switch await reading.value {
        case .success(let read):
            map = read
        case .failure(let error):
            guard jumps != jumpCount else {
                failed(error)
                return
            }
            // Sent elsewhere meanwhile: the book's own start is not needed any more.
            map = nil
        }
        let wasSentElsewhere = jumps != jumpCount
        if !wasSentElsewhere, let map { setPlace(ReaderTextRemap.shown(start, in: map), stored: start) }
        // As it is now: the coordinator may have opened the book, or moved on, meanwhile.
        await deriveListening()
        if !wasSentElsewhere, let surface { showPlace(on: surface) }
    }

    #if DEBUG
        /// Where the book opened and why (offsets only).
        private func logOpening(_ opening: ReaderOpening, listening: TextPosition?) {
            let what: String
            switch opening {
            case .listening(let kept):
                let keeping = kept.map { "\($0.chapterIndex):\($0.utf16Offset)" } ?? "none"
                what = "listening sentence \(listening.map { "\($0.chapterIndex):\($0.utf16Offset)" } ?? "?"), keeping \(keeping)"
            case .reading:
                what = "reading position"
            }
            Self.logger.info("Reader opened at the \(what, privacy: .public)")
        }
    #endif

    /// The stored listening position's sentence (the listening side's own sentences, found
    /// in the chapter's text whatever the style it is set in), marked paused, by its range in
    /// the stored text (`position` is a stored place, decision 121). Not over a sentence the
    /// coordinator showed meanwhile, nor after a Stop or a change of the book's text
    /// (`StoredListening`). A chapter that cannot be read marks none.
    func markStoredListening(at position: TextPosition, generation: Int) async {
        guard
            let sentence = try? await texts.sentence(
                chapter: position.chapterIndex, containingStored: position.utf16Offset, quietly: true)
        else { return }
        stored.read(
            ListeningMark(chapterIndex: position.chapterIndex, storedRange: sentence.stored, isActive: false),
            at: generation)
    }

    /// The book's shown text changed (decision 121): the paused sentence kept goes
    /// (`StoredListening.textChanged`). Where it began in the stored text, and the generation
    /// a new read of it is made under.
    func forgetStoredListening() -> (start: TextPosition?, generation: Int) {
        let start = stored.textChanged()
        return (start, stored.generation)
    }

    /// Keeps the last sentence the coordinator showed in this book, for when another book
    /// is opened for listening (`ListeningMark.shown`), while this book has a listening
    /// position.
    func rememberListening(_ mark: ListeningMark?) {
        stored.remember(
            mark, isOpenHere: app.playing.book?.bookID == bookID, hasPosition: app.playing.hasListeningPosition)
    }

    /// Listening stopped in this book (any Stop in the app, decision 68, or the end of the
    /// book, decision 91): no mark, no prompt, read-along off, the headphones' reveal
    /// dropped. Sets nil itself, never from the mirror. The reading progress stays (a held one
    /// until the next move of the text), and the sentence it stopped at is kept for the next
    /// Play (`stoppedSentence`), but none at the end (`StoppedSentence`).
    func listeningStopped(_ stop: ListeningStop) {
        // The coordinator handed the sentence it stopped at to the Play start, or the reader's
        // own Stop kept it, while the mirror may have dropped the mark first. Each in the
        // stored text (decision 121).
        stoppedSentence = StoppedSentence.after(stop, listening: listening?.storedStart, kept: stoppedSentence)
        stored.stopped()
        readAlong = ReadAlong()
        disarmPlayerReveal(because: "listening stopped")
        // A sentence still being placed is not shown after the Stop.
        markCount &+= 1
        listening = nil
        surface?.paintListening(nil)
        updateListeningOnScreen()
        #if DEBUG
            Self.logger.info("Listening stopped: no mark, read-along detached")
        #endif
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
            // In both texts, while the old surface still has the chapter the place is in.
            if let live = old.place, let stored = liveStoredPlace { setPlace(live, stored: stored) }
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
    /// keeps the place. Neither is a jump for Play (`showReadingPlace`, decision 118).
    private func showPlace(on surface: any ReaderSurface) {
        let showing = ReaderPlaceShowing.choose(reveals: revealNext, listening: listening, place: place)
        revealNext = false
        if case .listening? = showing { readAlong.engage() }
        showing?.show(on: surface)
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

    /// The bottom bar's Previous / Next Chapter: the user's own move (read-along detaches
    /// until its rest decides). A chapter's start is the same place in the stored and in the
    /// shown text.
    func goToChapter(_ index: Int) {
        guard (0..<chapterCount).contains(index) else { return }
        userMovedText("chapter")
        overtakeWaitingMoves()
        let start = TextPosition(chapterIndex: index)
        setPlace(start, stored: start)
        surface?.show(start, mark: nil)
    }

    // MARK: - Reading position

    /// Hands the place, in the stored text, to the facade, which coalesces the writes
    /// (`saveReadingPosition`).
    func saveReadingPosition(_ position: TextPosition) {
        guard phase == .reading else { return }
        let services = app.services
        let bookID = bookID
        Task { await services.saveReadingPosition(position, bookID: bookID) }
    }

    /// The scene is going away or the reader closes: the reading progress
    /// (`ReadingProgressKeeper.placeNow`: the live place mid-fling, unless held).
    func saveNow() {
        let live = liveStoredPlace
        guard let position = progress?.placeNow(live: live) ?? live else { return }
        saveReadingPosition(position)
    }

    func close() {
        saveNow()
        // Nothing of this book is read, or matched for, any more (`ChapterTextLoader.stop`).
        texts.stop()
        app.closeReader()
    }

    /// The text came to rest at `place` with `visible` on screen, both in the chapter the
    /// surface displays, whose map is `offsets` (nil only if it holds none): the place saved
    /// and handed to the coordinator is the stored one (decision 121).
    func settled(at place: TextPosition, title: String, visible: ClosedRange<Int>, offsets: OffsetMap?) {
        if phase == .opening {
            let milliseconds = (ContinuousClock.now - createdAt) / .milliseconds(1)
            Self.logger.info("First text on screen: \(milliseconds, format: .fixed(precision: 1)) ms after the reader opened")
            app.readerRise?.textShown()
        }
        phase = .reading
        // With the displayed chapter's own map; a surface that holds none stands where it
        // was sent.
        let stored = offsets.map { ReaderTextRemap.stored(place, in: $0) } ?? (place == self.place ? storedPlace : nil) ?? place
        setPlace(place, stored: stored)
        chapterIndex = place.chapterIndex
        physicalTitle = title
        navigationPlace = stored
        visibleOffsets = visible
        visibleStored = offsets.map { ReaderTextRemap.storedSpan(of: visible, in: $0) } ?? visible
        // The reading progress moves with the user's moves and with following while heard,
        // not with a paused sentence's reveal (decision 68).
        var progress = progress ?? ReadingProgressKeeper(opened: stored, keeping: nil)
        progress.rested(at: stored, isAudible: isPlayingHere)
        self.progress = progress
        saveReadingPosition(progress.place)
        // The reading progress, which the players' Stop over the reader and the end write
        // (decision 68), and where a play starts when this reader gives no start of its own
        // (requests-5 decision 38).
        app.services.coordinator.setReadingPlace(progress.place, bookID: bookID)
        refreshUnheardPlace()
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
        playStartMayHaveMoved()
    }

    /// The open book with no listening position sits where a play would start (decision 68),
    /// which is where this reader's Play would (decision 118): open for listening that way, it
    /// moves there (C13, nothing written), so the player over the text and Where Am I show
    /// where Play will start. At each rest and once the band settles (`playStartMayHaveMoved`).
    func refreshUnheardPlace() {
        guard phase == .reading else { return }
        let coordinator = app.services.coordinator
        if ReaderBookOpen.decide(snapshot: coordinator.snapshot, readerBookID: bookID) == .refreshPlace {
            Task { await coordinator.placeAtReadingPlace() }
        }
    }

    /// In the scrolling text, where Play starts may have moved without a rest: the bars, or
    /// the player's sheet over the text, came, went or moved (the follow line moves with the
    /// readable band, `ReadableBand`, `SheetCover`), or a chapter joined above the text at the
    /// strip's top, as after the book's opening (`ScrollPlayStart.leftStripTop`). Once nothing
    /// has changed for `PlayerRevealTiming.settle`, the open book sits there again
    /// (`refreshUnheardPlace`); not while the user moves the text, whose rest does it.
    func playStartMayHaveMoved() {
        guard surface?.showsPages == false else { return }
        playStartSettleTask?.cancel()
        playStartSettleTask = Task { [weak self] in
            try? await Task.sleep(for: PlayerRevealTiming.settle)
            guard !Task.isCancelled, let self, !readAlong.isUserMoving else { return }
            playStartSettleTask = nil
            refreshUnheardPlace()
        }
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
    var appearance: ReaderAppearance { bookFormatting.applying(to: app.readerAppearance) }

    func setAppearance(_ appearance: ReaderAppearance) {
        let global = bookFormatting.update(appearance, global: app.readerAppearance)
        if global != app.readerAppearance { app.setReaderAppearance(global) }
    }

    /// Where the contents sheet marks "you are here", in the stored text as the contents'
    /// entries are (decision 121).
    var currentStoredPosition: TextPosition {
        liveStoredPlace ?? openingPlace ?? TextPosition(chapterIndex: 0)
    }

    /// A jump to a search hit, a place of the shown text: the user's own move (read-along
    /// detaches until its rest decides, decision 73).
    func jump(to position: TextPosition, mark: Range<Int>?) {
        jump(to: position, isStored: false, mark: mark)
    }

    /// A jump from the contents or to a bookmark, places of the stored text (decision 121):
    /// shown where the chapter's text has it now.
    func jump(toStored position: TextPosition) {
        jump(to: position, isStored: true, mark: nil)
    }

    /// The jump, once its chapter's map is read (the read the surface then sets the text
    /// from), so that the reader knows the place in both texts while the chapter comes; a
    /// chapter's start is the same in both and is shown at once. A later jump, or a chapter
    /// button, overtakes one still waiting.
    func jump(to position: TextPosition, isStored: Bool, mark: Range<Int>?, keepControls: Bool = false) {
        userMovedText("jump")
        // The controls go, so the place jumped to (a page's first line, a marked search
        // hit) is not under the top bar.
        if !keepControls { isChromeVisible = false }
        overtakeWaitingMoves()
        guard position.utf16Offset > 0 else {
            setPlace(position, stored: position)
            surface?.show(position, mark: mark)
            return
        }
        let jump = jumpCount
        jumpRead = Task {
            do throws(BookTextError) {
                let map = try await texts.offsets(chapter: position.chapterIndex)
                guard jump == jumpCount else { return }
                let shown = isStored ? ReaderTextRemap.shown(position, in: map) : position
                setPlace(shown, stored: isStored ? position : ReaderTextRemap.stored(position, in: map))
                surface?.show(shown, mark: mark)
            } catch {
                if jump == jumpCount { failed(error) }
            }
        }
    }

    /// A new jump: one still waiting for its chapter, and the opening still waiting for the
    /// book's start, are overtaken and stop waiting.
    private func overtakeWaitingMoves() {
        jumpCount &+= 1
        jumpRead?.cancel()
        jumpRead = nil
        openingRead?.cancel()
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
        guard let place = liveStoredPlace else { return }
        await addBookmark(at: place)
    }

    /// A bookmark at `position`, a place of the stored text (decision 121). A failure stays
    /// off the screen for now and goes to the diagnostics log (the facade records it).
    /// Returns whether it was stored.
    @discardableResult
    func addBookmark(at position: TextPosition) async -> Bool {
        do throws(StorageError) {
            _ = try await app.services.addBookmark(at: position, bookID: bookID)
            return true
        } catch {
            Self.logger.error("Add Bookmark failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// The bookmarks between the first and the last character on screen, compared in the
    /// stored text (`visibleStored`, decision 121).
    private var bookmarksOnScreen: [Bookmark] {
        guard let visibleStored, phase == .reading else { return [] }
        return bookmarks.filter { $0.position.chapterIndex == chapterIndex && visibleStored.contains($0.position.utf16Offset) }
    }
}

/// Keep the previous global value as the fallback for books with no override.
struct BookFormattingPreference {
    private let key: String
    private let defaults: UserDefaults
    private var overrideValue: Bool?

    init(bookID: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = "readerBookFormatting." + bookID
        overrideValue = defaults.object(forKey: key) as? Bool
    }

    func applying(to global: ReaderAppearance) -> ReaderAppearance {
        var result = global
        if let overrideValue { result.showsBookFormatting = overrideValue }
        return result
    }

    mutating func update(_ edited: ReaderAppearance, global: ReaderAppearance) -> ReaderAppearance {
        if edited.showsBookFormatting != applying(to: global).showsBookFormatting {
            overrideValue = edited.showsBookFormatting
            defaults.set(edited.showsBookFormatting, forKey: key)
        }
        var shared = edited
        shared.showsBookFormatting = global.showsBookFormatting
        return shared
    }
}
