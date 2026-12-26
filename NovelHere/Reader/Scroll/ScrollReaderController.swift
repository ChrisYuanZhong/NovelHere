import CoreModel
import OSLog
import ReaderLayout
import UIKit

/// The scrolling reader (PLAN 4.5, the Scroll and Scroll (Infinite) page turns): the text
/// scrolls vertically, one chapter at a time or every chapter joined, and runs under the
/// Dynamic Island as in Photos, with room at a chapter's start and end
/// (`ScrollGeometry`). Each chapter is laid out off the main actor as one tall column at
/// the pages' own width (`ColumnLayoutEngine`), from the place outward, and drawn in slices
/// of a few hundred points by the pages' own code (`ColumnSlice`), so it looks exactly as
/// the pages do and switching never rewraps a line.
///
/// The chapters shown are blocks of one strip (`ScrollStrip`); which ones is the window's
/// policy (`ScrollWindow`): the place's chapter alone in Scroll, the chapters within a few
/// screens in Scroll (Infinite), never the whole book. A chapter joined above the screen
/// moves the offset by its height in the same pass, so the text holds still. The theme's
/// color and picture are a backdrop behind the moving text.
///
/// The place (`anchor`) is the character jumped to or laid out around until the user moves
/// the text, then the first line below the reading top. Scrolling and following are in
/// `+Scrolling`, the strip and its chapters in `+Window`, what the reader's model asks in
/// `+Surface`, the long-press menu in `+Selection`, VoiceOver in `+Accessibility`, the bottom
/// bar's chapter scrubber in `+Scrub`, the status bar's tap (to the chapter's start) in
/// `+ChapterStart`, and a change of the book's text (decision 121) in `+TextChange`.
final class ScrollReaderController: UIViewController, ReaderSurfaceController {
    /// What a chapter not shown yet is awaited for, and where its text goes once it comes.
    enum TargetKind: Equatable {
        /// A jump: the chapter's top, or the line at the band's top (`jumpOffset`).
        case jump
        /// The reader's place where the book opens or the page turn changed: placed as a jump
        /// is, but no jump for Play (`showReadingPlace`, decision 118).
        case opening
        /// A new layout: the line at the band's top (`anchorOffset`).
        case layout
        /// Following the voice into the chapter (`followOffset`).
        case follow(ListeningMark)
        /// The chapter's end (VoiceOver scrolling back past a chapter's start).
        case chapterEnd

        /// What a target of this kind keeps the place as once shown (`ScrollPlayStart.keptJump`):
        /// a jump's, an opening's or a new layout's; nil for following and a chapter's end,
        /// which keep no place.
        var shown: ScrollPlayStart.Shown? {
            switch self {
            case .jump: .jump
            case .opening: .opening
            case .layout: .layout
            case .follow, .chapterEnd: nil
            }
        }

        /// The target a new layout awaits for the place kept (`anchor`): with nothing shown yet,
        /// the jump or the opening that kept it (`keptJump`); else a new layout around it.
        static func relayout(keptJump: Bool, isShowingText: Bool) -> TargetKind {
            isShowingText ? .layout : (keptJump ? .jump : .opening)
        }
    }

    struct Target: Equatable {
        var position: TextPosition
        var kind: TargetKind
        /// An explicit reveal (decisions 58, 69): once the chapter is shown, the text glides
        /// to the target from a screen short of it on the side it comes from.
        var glide: ReturnGlide.Travel?
        /// A jump's or a layout's place after a change of the book's text (decision 121): the
        /// screen y its line's top had in the text of before, where the new text shows it
        /// again (`ScrollGeometry.offset(showing:lineAt:)`), so the line the reader was on
        /// does not move. Nil: where its kind puts it.
        var lineY: CGFloat?
    }

    /// A chapter's text being read for a layout.
    struct Reading {
        let id: Int
        let anchor: Int
        let task: Task<Void, Never>
    }

    /// Held strongly: the model holds its surface weakly, and a chapter read late must still
    /// find it.
    let reader: ReaderModel
    /// The theme's color and picture, still behind the moving text.
    let backdrop = UIImageView()
    let scrollView = ReadingScrollView()
    /// One for the controller's life: a column is kept by text and page, so a change of
    /// colors finds it and anything else is another key.
    let engine = ColumnLayoutEngine()
    /// Scroll (Infinite): every chapter joined.
    private(set) var isContinuous: Bool
    private(set) var style: ReaderTextStyle?
    private(set) var geometry: ScrollGeometry?
    /// The chapters shown (`+Window` changes it).
    var strip = ScrollStrip()
    /// The layout `strip` was made in: until a new layout's first chapter comes, the old
    /// strip stays on screen and does not grow.
    var stripLayout = 0
    /// The current layout's chapters: set, and laid out as far as reported.
    var chapters: [Int: ScrollChapter] = [:]
    /// What each block of the strip draws (an older layout's while a new one comes).
    var blocks: [Int: ScrollChapter] = [:]
    /// The column each block was last placed with; its chapter's may be newer while the
    /// change waits for rest (`needsStripSync`).
    var blockColumns: [Int: ChapterColumn] = [:]
    /// Chapters' texts being read for the current layout.
    var reading: [Int: Reading] = [:]
    var readCount = 0
    /// Chapters that could not be read in this layout: the window does not ask for them
    /// again, a target does.
    var failed = FailedChapters()
    /// Counts the layouts: a chapter read for an older one is dropped.
    var layoutCount = 0
    /// The reader's place (`ReaderSurface.place`).
    var anchor: TextPosition?
    /// The place stays the anchor (after a jump or a new layout) until the user moves the
    /// text.
    var keepsAnchor = false
    /// The anchor kept is a jump's (contents, a bookmark, a search hit, the chapter buttons,
    /// the status bar's tap, VoiceOver's next chapter), not the book's opening's or a switch of
    /// the page turn's (decision 118) nor a new layout's around the place on screen: the
    /// reader's Play starts there (decision 93, `playPlace`). Read only while `keepsAnchor`.
    var keptJump = false
    /// A chapter on its way to the screen, and where its text goes.
    var target: Target?
    /// The strip's chapters are being read again after a change of the book's text, to see
    /// whether any of them changed (`+TextChange`, decision 121); nil otherwise.
    var textCheck: TextCheck?
    var textCheckCount = 0
    /// A search hit to mark once it is on screen, and the one marked now.
    var pendingMark: (chapter: Int, range: Range<Int>)?
    var flashing: (chapter: Int, range: Range<Int>)?
    var unmarking: Task<Void, Never>?
    private(set) var listening: ListeningMark?
    private(set) var chrome = ReaderChrome()
    private(set) var pageColor = UIColor.systemBackground
    /// The theme's page not shown yet: it comes with the text in its colors (`setBackground`).
    private var heldBackground: (color: UIColor, picture: UIImage?)?
    /// A change of colors alone waits for the text on screen (`recolor`): the page, the slices
    /// and their marks keep the colors of before.
    private(set) var isHoldingColors = false
    /// The marks' colors of before, while the colors are held.
    private var heldMarkColors: ReaderMarkColors?
    /// Counts the changes of colors and the new layouts: a chapter read for an older one's
    /// colors is not shown.
    private var recolorCount = 0
    /// Our own animated scroll (following the voice) is under way: changes above the screen
    /// wait for its end.
    var isAnimatingFollow = false
    /// Our own animated scroll to a chapter's start (the status bar's tap, `+ChapterStart`)
    /// is under way: changes above the screen wait for its end, as for following.
    var isAnimatingToStart = false
    /// An explicit reveal is stopping a fling where it is (requests-6 decision 53): the end
    /// of the momentum that this reports is not a rest, since the reveal moves on at once.
    var isStoppingMomentum = false
    /// Our own animated scroll is being stopped where it is (`stopOwnScrollAnimation`): the
    /// end of the animation that UIKit reports at once is not a rest, since the caller moves
    /// the text on (a jump, a chapter, a VoiceOver scroll, a reveal, a scrub) and reports its
    /// own rest (decision 73: a user's move is decided at its own rest, not where it began).
    var isStoppingOwnAnimation = false
    /// An explicit reveal's glide (decisions 58, 69, `+Scrolling`) is under way: changes
    /// above the screen wait for its end, as for following.
    var isGliding = false
    var returnGlide: ReturnGlide?
    /// The sentence the glide under way brings into view: a second explicit reveal of it
    /// leaves the glide alone (`RevealPlan`).
    var glideSentence: TextPosition?
    /// Moves the text each display frame of the glide; its target is a weak proxy.
    var glideLink: CADisplayLink?
    var autoLink: CADisplayLink?
    var autoScroll = AutoScrollMotion()
    var keepsVisibleNeighbors = false
    /// The room under the strip's end (requests-10): the scroll view's bottom inset, and what
    /// following and Back to Listening Position may use, so the last lines can rise above
    /// the reader's compact player (`updateRoom`).
    private(set) var bottomRoom: CGFloat = 0

    // The bottom bar's scrub (`+Scrub`, design.md §1.8 "Scroll").
    /// A finger scrubs the chapter on screen: only the scrub moves the text, nothing is
    /// reported or saved until it ends, and the window releases nothing.
    var isScrubbing = false
    /// The chapter scrubbed: the place's at the hold (for a long TXT chapter, the part).
    var scrubChapter: Int?
    var scrubSection: Range<Int>?
    /// The offset the scrub began at, relative to the scrubbed chapter's block origin (joins
    /// above move origins), which its range includes.
    var scrubHold: CGFloat?
    /// Where the scrub takes the text, relative to the same origin; nil once it is there.
    var scrubTarget: CGFloat?
    /// The text on its way there, relative to the same origin (requests-5 decision 44).
    var scrubGlide: ScrubGlide?
    /// Moves the text a share of the step each display frame while it is on its way; its
    /// target is a weak proxy.
    var scrubLink: CADisplayLink?
    /// A change above the screen waits for rest.
    var needsStripSync = false
    /// The offset is being moved by a strip change, not by scrolling.
    var isShifting = false
    var isApplyingWindow = false
    /// The slices last tiled, by key, and those not final yet (made again as their column
    /// grows).
    var tiledSlices: [ReadingScrollView.SliceKey: ColumnSliceRange] = [:]
    var unfinished: Set<ReadingScrollView.SliceKey> = []
    /// A VoiceOver scroll from this chapter: the next rest announces where it came to.
    var announcesFrom: Int?
    /// What the last VoiceOver scroll said (`ScrollStatus`).
    var lastScrollStatus: String?
    /// Which chapters run on from the one before (TXT parts), for the book's chapters as
    /// last listed (`refreshJoins`).
    private(set) var joins = ChapterJoins(nil)

    /// The long-pressed selection and its menu (`+Selection`), on the root view.
    lazy var sentenceMenu = makeSentenceMenu()

    #if DEBUG
        /// The glide under way, measured (`GlideTrace`).
        var glideTrace: GlideTrace?
        /// Glides started in this process (`-NHReturnBench double` counts them).
        static var glideCount = 0
        /// The scripted scroll of `-NHScrollBench 1` (`+Bench`).
        var bench: ScrollBench?
        /// Strip changes that moved the offset, and their sum, for the bench.
        var shiftCount = 0
        var shiftTotal: CGFloat = 0
    #endif

    static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Reader")

    init(reader: ReaderModel, continuous: Bool) {
        self.reader = reader
        isContinuous = continuous
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ScrollReaderController is not decoded from archives")
    }

    isolated deinit {
        for read in reading.values { read.task.cancel() }
        textCheck?.task?.cancel()
        unmarking?.cancel()
        scrubLink?.invalidate()
        glideLink?.invalidate()
        autoLink?.invalidate()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = pageColor
        backdrop.contentMode = .scaleAspectFill
        backdrop.clipsToBounds = true
        backdrop.backgroundColor = pageColor
        view.addSubview(backdrop)
        scrollView.delegate = self
        scrollView.tiles = self
        scrollView.readingElement.source = self
        scrollView.backgroundColor = .clear
        // The text runs under the island and the home indicator; nothing blurs it there.
        scrollView.contentInsetAdjustmentBehavior = .never
        if #available(iOS 26, *) { scrollView.topEdgeEffect.isHidden = true }
        // The status bar's tap goes to the chapter's start, never the strip's top (an earlier
        // chapter or part): `scrollViewShouldScrollToTop` moves the text itself and refuses.
        scrollView.scrollsToTop = true
        scrollView.alwaysBounceVertical = true
        scrollView.showsHorizontalScrollIndicator = false
        // In Scroll (Infinite) the content is the window, not the book: no indicator (nor in
        // Scroll for a chapter cut into parts, `applyWindow`).
        scrollView.showsVerticalScrollIndicator = !isContinuous
        view.addSubview(scrollView)
        installGestures()
        // The fingers on the text, for auto-follow (requests-6 decision 48).
        view.addGestureRecognizer(SurfaceTouchRecognizer { [weak reader] began, ended in
            reader?.surfaceTouches(began: began, ended: ended)
        })
        NotificationCenter.default.addObserver(
            self, selector: #selector(sceneEnteredBackground(_:)), name: UIScene.didEnterBackgroundNotification,
            object: nil)
    }

    /// The scene went to the background mid-glide (decision 69): no display frame comes
    /// there, so the glide ends at its target at once and the text rests, and nothing waits
    /// for it (following, the window's release).
    @objc private func sceneEnteredBackground(_ notification: Notification) {
        guard let scene = notification.object as? UIScene, scene === view.window?.windowScene,
            let glide = returnGlide
        else { return }
        endReturnGlide()
        setOffset(glide.to)
        settle()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        backdrop.frame = view.bounds
        scrollView.frame = view.bounds
        scrollView.contentSize = CGSize(width: view.bounds.width, height: strip.height)
        updateGeometry()
        updateRoom()
    }

    /// The top bar came or went too: what it covers is not on screen (requests-6 decision 54).
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateGeometry()
        updateRoom()
        if isAttached { reader.surfaceVisibleTextChanged() }
    }

    /// A scrub cannot outlive the screen: it ends, saved, and its display link goes; so does
    /// a glide's.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isScrubbing { interruptScrub() }
        stopScrubLink()
        endReturnGlide()
    }

    // MARK: - Layout

    func setStyle(_ style: ReaderTextStyle) {
        guard style != self.style else { return }
        let keepsColumns = self.style?.laysOutLike(style) == true
        if !isHoldingColors { heldMarkColors = markColors }
        self.style = style
        // VoiceOver reads the text in the book's language; its own choice when the book names none.
        scrollView.readingElement.accessibilityLanguage = style.language
        if !updateGeometry() { layOutAgain(keepingColumns: keepsColumns) }
    }

    /// The text's geometry from the view's size, the window's safe area and the margins; a
    /// change lays the chapters out again. True when it changed.
    @discardableResult
    func updateGeometry() -> Bool {
        guard let style, isViewLoaded, let window = view.window, view.bounds.width > 0, view.bounds.height > 0 else {
            return false
        }
        let insets = textInsets(in: window)
        let page = PageGeometry(size: view.bounds.size, safeArea: insets, margin: style.horizontalMargin)
        let geometry = ScrollGeometry(page: page, readingTop: insets.top)
        guard geometry != self.geometry else { return false }
        // A rotation or bars pinned mid-scrub: the scrub ends first, saved where it is.
        interruptScrub()
        // The place on screen, found with the geometry it is shown in (a rotation's new
        // reading top would read the old strip wrongly).
        keepPlaceOnScreen()
        self.geometry = geometry
        reader.texts.setPage(geometry.page.spec, scale: traitCollection.displayScale)
        reader.practiceLayoutReady(geometry.page.spec)
        scrollView.overscan = (ScrollGeometry.overscanScreens * geometry.screen).rounded()
        layOutAgain(keepingColumns: false)
        updateRoom()
        return true
    }

    /// The place on screen becomes the kept anchor for a new layout or a change of the window
    /// (a new layout's, not a jump's: `keptJump`); a place already kept stays, and why.
    private func keepPlaceOnScreen() {
        if !keepsAnchor {
            if let live = livePlace { anchor = live }
            keptJump = false
        }
        if anchor != nil { keepsAnchor = true }
    }

    /// Lays the text out anew (another style or geometry) around the place: the old strip
    /// stays on screen until the place's chapter comes, which then shows the place's line
    /// at the band's top. With `keepingColumns` (only the colors changed) every chapter is
    /// set in the new colors and keeps its column, and nothing moves.
    func layOutAgain(keepingColumns: Bool) {
        if keepingColumns, !strip.blocks.isEmpty {
            recolor()
            return
        }
        // The old strip stays only until the new layout's text comes: no colors are held for it.
        recolorCount += 1
        endRecolorHold()
        interruptScrub()
        // A new layout reads every chapter anyway: it goes around the new text's place.
        if let check = endTextCheck(), target == nil {
            target = Target(position: check.target.position, kind: check.target.kind)
        }
        keepPlaceOnScreen()
        layoutCount += 1
        for chapter in chapters.values { chapter.cancel() }
        chapters = [:]
        for read in reading.values { read.task.cancel() }
        reading = [:]
        failed = FailedChapters()
        closeMenu()
        guard geometry != nil, style != nil else { return }
        if target == nil, let anchor {
            target = Target(position: anchor, kind: .relayout(keptJump: keptJump, isShowingText: !strip.blocks.isEmpty))
        }
        guard let target else { return }
        prepare(target.position.chapterIndex, around: anchorOffset(of: target))
    }

    /// The chapters shown and being prepared, set in the new colors; their columns stay. The new
    /// page (`setBackground`) and the slices on screen come in together, once the chapters on
    /// screen are read in the new colors and drawn: until then the old page stays behind the old
    /// text, which would be unreadable on the new one. The other chapters follow as they are
    /// read. Asked again for a strip shown anew meanwhile (`resetStrip`): the page then waits for
    /// that strip's chapter.
    func recolor() {
        guard let style else { return }
        let texts = reader.texts
        recolorCount += 1
        let id = recolorCount
        isHoldingColors = true
        var seen: Set<ObjectIdentifier> = []
        var onScreen: [(chapter: ScrollChapter, read: Task<ReaderChapter?, Never>)] = []
        var others = onScreen
        let visible = visibleRange
        for chapter in Array(blocks.values) + Array(chapters.values) where seen.insert(ObjectIdentifier(chapter)).inserted {
            let index = chapter.index
            // Nil: it cannot be read, or not in these colors any more.
            let read = Task { try? await texts.chapter(index, style: style) }
            let block = blocks[index] === chapter ? strip.block(chapter: index) : nil
            if let block, block.bottom > visible.lowerBound, block.top < visible.upperBound {
                onScreen.append((chapter, read))
            } else {
                others.append((chapter, read))
            }
        }
        Task { [weak self, onScreen, others] in
            var recolored: [(chapter: ScrollChapter, text: ReaderChapter)] = []
            for (chapter, read) in onScreen {
                if let text = await read.value { recolored.append((chapter, text)) }
            }
            await self?.showRecolored(recolored, recolor: id)
            for (chapter, read) in others {
                guard let text = await read.value else { continue }
                guard let self, id == recolorCount else { return }
                apply([(chapter, text)], ready: [:])
            }
        }
        // Texts on their way in the old colors are read again in the new.
        let pending = reading
        reading = [:]
        for (index, read) in pending {
            read.task.cancel()
            prepare(index, around: read.anchor)
        }
        // The chapters read again after a change of the book's text are read in the new
        // colors (the read in the old ones gives nothing any more).
        startTextCheck()
    }

    /// The chapters on screen, read in the new colors: their visible slices are drawn off the main
    /// actor, then shown with the new page in one transaction. A chapter that could not be read
    /// is not here, and holds nothing up. Nothing for a change of colors a later one replaced.
    private func showRecolored(_ recolored: [(chapter: ScrollChapter, text: ReaderChapter)], recolor id: Int) async {
        guard id == recolorCount else { return }
        let colors = markColors
        var drawing: [ReadingScrollView.SliceKey: Task<ScrollSliceView.Recolored?, Never>] = [:]
        for (key, view) in scrollView.visible {
            guard let text = recolored.first(where: { shows(key, $0.chapter) })?.text.text else { continue }
            drawing[key] = Task { await view.recolored(as: text, colors: colors) }
        }
        var ready: [ReadingScrollView.SliceKey: ScrollSliceView.Recolored] = [:]
        for (key, task) in drawing { ready[key] = await task.value }
        guard id == recolorCount else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        endRecolorHold()
        apply(recolored, ready: ready)
        CATransaction.commit()
    }

    /// The chapters take their text in the new colors, and their slices show it.
    private func apply(
        _ recolored: [(chapter: ScrollChapter, text: ReaderChapter)],
        ready: [ReadingScrollView.SliceKey: ScrollSliceView.Recolored]
    ) {
        for (chapter, text) in recolored {
            chapter.recolor(text)
            // Another text by now (decision 121): its own layout is on its way.
            guard chapter.chapter.text === text.text else { continue }
            for (key, view) in scrollView.live where shows(key, chapter) {
                view.recolor(
                    as: text.text, colors: markColors, ready: ready[key],
                    isOnScreen: view.frame.intersects(scrollView.bounds))
            }
        }
    }

    /// The slice is one of this chapter's, as the strip shows it.
    private func shows(_ key: ReadingScrollView.SliceKey, _ chapter: ScrollChapter) -> Bool {
        key.chapter == chapter.index && key.layout == chapter.layout && blocks[key.chapter] === chapter
    }

    /// The colors held for a change of colors end: the new page shows, if one waits.
    private func endRecolorHold() {
        isHoldingColors = false
        showHeldBackground()
    }

    /// Scroll (Infinite) or Scroll, from the appearance. Joining lets the window grow;
    /// leaving it keeps the place's chapter alone, the place unmoved.
    func setContinuous(_ continuous: Bool) {
        guard continuous != isContinuous else { return }
        interruptScrub()
        isContinuous = continuous
        guard !continuous, let geometry else {
            applyWindow()
            return
        }
        keepPlaceOnScreen()
        applyWindow()
        setOffset(geometry.clamped(scrollView.contentOffset.y, in: strip, room: bottomRoom))
        settle()
    }

    // MARK: - The page

    /// The backdrop exists from the start: a new surface gets its picture before its view
    /// loads (`ReaderModel.attach`), and keeps it. A new color over text on screen comes with
    /// the text in its new colors (`recolor`), which the model asks for in the same update,
    /// before or after this: at once only when no such change came by the update's end.
    func setBackground(_ color: UIColor, picture: UIImage?) {
        heldBackground = (color, picture)
        guard !isHoldingColors else { return }
        guard isViewLoaded, !strip.blocks.isEmpty, color != pageColor else {
            showHeldBackground()
            return
        }
        Task { [weak self] in
            guard let self, !isHoldingColors else { return }
            showHeldBackground()
        }
    }

    private func showHeldBackground() {
        guard let (color, picture) = heldBackground else { return }
        heldBackground = nil
        pageColor = color
        backdrop.backgroundColor = color
        backdrop.image = picture
        guard isViewLoaded else { return }
        view.backgroundColor = color
    }

    /// Pinned bars change where the text goes, and so does the bottom bar's band while
    /// they stay; the footer and 回到朗读位置 change nothing (there is no footer, and the
    /// button floats below the band). Whether the bars show and whether a sheet is up are
    /// what the status bar's tap asks (`+ChapterStart`).
    func setChrome(_ chrome: ReaderChrome) {
        let old = self.chrome
        self.chrome = chrome
        if chrome.barsPinned != old.barsPinned || (chrome.barsPinned && chrome.pinnedBottomInset != old.pinnedBottomInset) {
            updateGeometry()
        }
        // Whether the player sheet counts depends on the band the bars leave (`SheetCover`).
        updateRoom()
    }

    // MARK: - The room under the text (requests-10)

    /// The room under the strip's end follows the reader's player sheet: while the compact
    /// sheet covers the lower part of the text, the book's last lines (in Scroll, a
    /// chapter's) can rise above it (`ScrollGeometry.sheetRoom`), by following, the
    /// headphones, Back to Listening Position or the finger. The room the sheet leaves behind
    /// (gone large or away) goes only as far as the text at rest does not use it
    /// (`ScrollGeometry.room`), so the text the user reads never jumps; while the finger,
    /// momentum, a scrub or our own animation has the text, the room only grows.
    func updateRoom() {
        guard let geometry else { return }
        let sheet = geometry.sheetRoom(sheetTop: playerSheetTop(over: baseReadableBand))
        let isMoving = scrollView.isTracking || scrollView.isDecelerating || isAnimatingFollow || isAnimatingToStart
            || isGliding || isScrubbing
        let room: CGFloat
        if isMoving {
            room = max(sheet, bottomRoom)
        } else {
            // Text still pulled past the end keeps no more room than it is in.
            let offset = min(scrollView.contentOffset.y, strip.height + bottomRoom - geometry.screen)
            room = geometry.room(sheetRoom: sheet, keeping: offset, in: strip)
        }
        guard room != bottomRoom else { return }
        #if DEBUG
            Self.logger.info("Room under the text: \(Int(self.bottomRoom)) → \(Int(room)) pt (sheet \(Int(sheet)))")
        #endif
        bottomRoom = room
        // The scroll view's inset is ours (`contentInsetAdjustmentBehavior` is `.never`).
        scrollView.contentInset.bottom = room
    }

    func setListening(_ sentence: ListeningMark?) {
        let old = listening
        listening = sentence
        guard old != sentence else { return }
        redraw([old, sentence].compactMap { $0.map(onStrip).map { ($0.chapterIndex, $0.utf16Range) } })
    }

    /// The sentence where the chapter the strip draws has it (`ListeningMark.drawn`, decision
    /// 121): what is marked on the strip's lines and measured against them. After a change
    /// of the book's text the strip of before stays on screen until the new text is laid
    /// out, while the reader's mark is already placed in the new text; the strip keeps the
    /// mark on the same words, and reads on from them, meanwhile. A sentence of a chapter
    /// not in the strip stays as it came.
    func onStrip(_ sentence: ListeningMark) -> ListeningMark {
        sentence.drawn(in: blocks[sentence.chapterIndex]?.chapter)
    }

    /// The book's joined chapters, read again when its chapter count changes (the books'
    /// list came, or the book was imported again).
    func refreshJoins() {
        guard joins.chapterCount != reader.chapterCount else { return }
        joins = ChapterJoins(reader.book)
    }

    // MARK: - What is on screen

    /// The place found on screen now, ignoring the anchor.
    var livePlace: TextPosition? {
        geometry?.place(in: strip, columns: blockColumns, offset: scrollView.contentOffset.y)
    }

    /// The strip range on screen.
    var visibleRange: Range<CGFloat> {
        let top = scrollView.contentOffset.y
        return top..<(top + scrollView.bounds.height)
    }

    /// Not scrolling, by the finger, by momentum, by a scrub or by ourselves.
    var isAtRest: Bool {
        #if DEBUG
            if bench?.isMoving == true { return false }
        #endif
        return !scrollView.isTracking && !scrollView.isDragging && !scrollView.isDecelerating && !isAnimatingFollow
            && !isAnimatingToStart && !isGliding && !isScrubbing
    }

    /// The place's chapter, which the title capsule, the scrubber and the status bar's tap
    /// use (for a long TXT chapter, the part).
    var placeChapter: Int? {
        (keepsAnchor ? anchor : livePlace ?? anchor)?.chapterIndex
    }

    /// What is marked in a chapter: the sentence read aloud, a search hit, the selection.
    func marks(for chapter: Int) -> PageMarks {
        let selection = sentenceMenu.selection
        return PageMarks(
            listening: listening.map(onStrip), chapter: chapter, mark: flashing?.chapter == chapter ? flashing?.range : nil,
            selection: selection?.chapterIndex == chapter ? selection?.range : nil)
    }

    /// Redraws the slices whose lines (and the neighbor lines they draw) meet the ranges.
    func redraw(_ ranges: [(chapter: Int, range: Range<Int>)]) {
        guard !ranges.isEmpty else { return }
        scrollView.reconfigure { key in
            guard let span = drawnSpan(of: key) else { return false }
            return ranges.contains { $0.chapter == key.chapter && $0.range.overlaps(span) }
        }
    }

    /// The text a tiled slice draws, its neighbor lines included.
    private func drawnSpan(of key: ReadingScrollView.SliceKey) -> Range<Int>? {
        guard let slice = tiledSlices[key], let column = blockColumns[key.chapter], !slice.lines.isEmpty,
            slice.lines.upperBound <= column.lines.count
        else { return nil }
        let first = column.lines[max(slice.lines.lowerBound - 1, 0)]
        let last = column.lines[min(slice.lines.upperBound, column.lines.count - 1)]
        return first.range.lowerBound..<max(last.range.upperBound, first.range.lowerBound + 1)
    }

    /// Marks a search hit for a moment.
    func flash(_ mark: (chapter: Int, range: Range<Int>)) {
        unmarking?.cancel()
        let old = flashing
        flashing = mark
        redraw([old, mark].compactMap { $0 })
        unmarking = Task { [weak self] in
            try? await Task.sleep(for: SearchHitMark.duration)
            guard let self, !Task.isCancelled, let shown = flashing else { return }
            flashing = nil
            redraw([shown])
        }
    }
}

// The slices of the strip, for the scroll view to tile.
extension ScrollReaderController: ScrollTileSource {
    func slices(meeting band: Range<CGFloat>) -> [(key: ReadingScrollView.SliceKey, frame: CGRect)] {
        var result: [(key: ReadingScrollView.SliceKey, frame: CGRect)] = []
        var tiled: [ReadingScrollView.SliceKey: ColumnSliceRange] = [:]
        for block in strip.blocks where block.bottom > band.lowerBound && block.top < band.upperBound {
            guard let chapter = blocks[block.chapter], let column = blockColumns[block.chapter],
                let width = chapter.spec?.size.width
            else { continue }
            let columnBand = (band.lowerBound - block.origin)..<(band.upperBound - block.origin)
            for slice in column.slices(overlapping: columnBand, height: ScrollGeometry.sliceHeight) {
                let key = ReadingScrollView.SliceKey(chapter: block.chapter, layout: chapter.layout, index: slice.index)
                tiled[key] = slice
                let frame = CGRect(
                    x: 0, y: block.stripY(slice.band.lowerBound), width: width,
                    height: slice.band.upperBound - slice.band.lowerBound)
                result.append((key, frame))
            }
        }
        tiledSlices = tiled
        return result
    }

    func configure(_ view: ScrollSliceView, for key: ReadingScrollView.SliceKey, drawingNow: Bool) {
        guard let range = tiledSlices[key], let chapter = blocks[key.chapter], chapter.layout == key.layout,
            let column = blockColumns[key.chapter], let spec = chapter.spec, range.lines.upperBound <= column.lines.count
        else {
            view.clear()
            return
        }
        let text = chapter.chapter.text
        let marks = marks(for: key.chapter)
        let markColors = isHoldingColors ? heldMarkColors : self.markColors
        // The same lines in the same text keep their slice: only the marks may be new.
        if let shown = view.content, shown.text === text, shown.range.index == range.index,
            shown.range.band == range.band, shown.range.isFinal == range.isFinal
        {
            view.setMarks(marks, colors: markColors)
            return
        }
        view.show(
            ScrollSliceView.Content(text: text, column: column, range: range, spec: spec), marks: marks, colors: markColors,
            drawingNow: drawingNow)
        if range.isFinal { unfinished.remove(key) } else { unfinished.insert(key) }
        loadPictures(of: range, in: column, text: text, spec: spec, into: view)
    }

    /// The slice's pictures (those of its lines and of the neighbor lines it draws), decoded
    /// off the main actor at the size they are drawn (`ChapterTextLoader.decodedPixels`), as
    /// the pages decode them, and shown as each comes.
    private func loadPictures(
        of range: ColumnSliceRange, in column: ChapterColumn, text: ChapterText, spec: PageSpec, into view: ScrollSliceView
    ) {
        let start = column.lines[max(range.lines.lowerBound - 1, 0)].range.lowerBound
        let end = column.lines[min(range.lines.upperBound, column.lines.count - 1)].range.upperBound
        let pictures = text.pictures.filter { (start..<end).contains($0.key) }.map(\.value)
        guard !pictures.isEmpty, let limit = style?.imageMaxPixels else { return }
        view.picturesLoad = reader.texts.loadPictures(
            pictures.map { ($0.name, text.displaySize(of: $0, in: spec)) }, scale: view.traitCollection.displayScale,
            limit: limit
        ) { [weak view] name, image in
            view?.addPicture(image, named: name)
        }
    }
}
