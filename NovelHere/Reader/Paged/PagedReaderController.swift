import CoreModel
import ListeningShared
import OSLog
import ReaderLayout
import UIKit

/// The paged reader (PLAN 4.5 "Paged reader", the slide, curl and none page turns): a
/// `UIPageViewController` keeping about three pages alive, each drawn by ReaderLayout from a
/// chapter laid out off the main actor (`PageLayoutEngine`), with pages flowing from one
/// chapter into the next and back. The chapter on screen and the ones on either side are
/// read and laid out ahead, so a turn into the next chapter finds its first page ready.
///
/// Chapters are laid out from their start, so a chapter's pages break the same however the
/// reader came to it (turning, a search hit, a bookmark, following the voice). The reader's
/// place (`anchor`) is the first character of the page the reader turned to (or the
/// character jumped to); a change of size, rotation, font or spacing lays every chapter out
/// anew around it, so the same character begins the page shown and the place never drifts.
/// A change of color alone keeps the pages. Turning and
/// gestures are in `PagedReaderController+Turning`, what the reader's model asks of it in
/// `PagedReaderController+Surface`.
final class PagedReaderController: UIViewController, ReaderSurfaceController {
    /// Held strongly: the model holds its surface weakly, and a chapter read late must still
    /// find it.
    let reader: ReaderModel
    private(set) var turn: PageTurn
    private(set) var pageController: UIPageViewController
    /// The layout engine of the current layout. Each new layout gets a new one: the engine
    /// hands back a pagination it kept for the same text and page whatever character it was
    /// laid out around, so a size used earlier (19, 24, back to 19) would come back with
    /// pages cut around an older place, and the reader's sentence would no longer be at the
    /// top. Within one layout every chapter is laid out once and kept here anyway; a change
    /// of color alone keeps the engine, whose paginations are those of the new colors.
    private(set) var engine = PageLayoutEngine()
    private(set) var style: ReaderTextStyle?
    private(set) var geometry: PageGeometry?
    /// The chapters set and laid out for this style and geometry, by index.
    private(set) var chapters: [Int: ChapterPages] = [:]
    /// Chapters being read and set.
    private var reading: [Int: Task<Void, Never>] = [:]
    /// Counts the layouts: a chapter read for an older one is dropped.
    private var layoutCount = 0
    /// The reader's place (`ReaderSurface.place`).
    var anchor: TextPosition?
    /// A page made for a jump, a tap's turn or a new layout that cannot be drawn yet: the
    /// page before stays on screen until it can.
    var waiting: (page: PageViewController, direction: UIPageViewController.NavigationDirection, animated: Bool)?
    /// A search hit to mark once its page is shown.
    var pendingMark: (chapter: Int, range: Range<Int>)?
    private(set) var listening: ListeningMark?
    private(set) var pageColor = UIColor.systemBackground
    /// The theme's picture, fitted to the pages' size once that is done (`fitBackdrop`).
    private(set) var backdrop: PageBackdrop?
    private var fitting: Task<Void, Never>?
    /// Every page made and alive: the one shown, those the page view keeps beside it, and
    /// one waiting.
    let pages = NSHashTable<PageViewController>.weakObjects()
    /// The pages after and before the one shown, made and drawn ahead where the page view keeps
    /// none itself (`makeAhead`); never shown themselves.
    private var ahead: [PageViewController] = []
    /// A finger is turning a page.
    var isUserTurning = false
    /// A turn of the reader's own (a tap, following the voice) is animating.
    var isAnimatingTurn = false
    /// The layouts asked for while a finger was turning a page, done when it is let go.
    var deferredLayout = DeferredLayout()
    /// The loader's text version when the reader last told of a change of the book's text
    /// (`textChanged(at:)`, decision 121): a page of a chapter read before it is of the old
    /// text, and its rest moves no place and is not reported (`isOfOldText`).
    var newTextVersion = 0
    /// A finger turned to a page of the old text while the new text's layout waited for it:
    /// the model was told where (`surfaceRestedOnOldText`) and answers with the place in the
    /// new text, which that layout then goes around; it is not made around the place of
    /// before the turn meanwhile.
    var awaitsNewTextPlace = false
    /// A VoiceOver turn: the next page shown says its number.
    var announcesPage = false
    /// A tap's turn asked for during a turn's animation, made when it ends (forward or
    /// back): quick taps are not lost to a page curl's longer animation.
    var queuedTurn: Bool?
    /// An explicit reveal (回到朗读位置, Play, Read from Here) asked for while a page turned:
    /// made, to the sentence read aloud then, as soon as the turn ends (requests-6 decision 53).
    var owedReveal: Reveal?
    /// What lies over the text (`ReaderChrome`).
    private(set) var chrome = ReaderChrome()
    /// The changes of a curling page view's size under way: its new layout waits for the
    /// last to end (`viewWillTransition`).
    private var sizeChanges = 0
    /// Swipes that turn the page when pages turn without animation, which has no dragging.
    let swipes = [UISwipeGestureRecognizer(), UISwipeGestureRecognizer()]

    // The bottom bar's scrub (`PagedReaderController+Scrub`, design.md §1.8 "Paged").
    /// A finger is scrubbing the chapter on screen: no turn, reveal or report until it ends.
    var isScrubbing = false
    /// The chapter being scrubbed.
    var scrubChapter: Int?
    /// The page step waiting for the turn in flight (the latest reached during it).
    var pendingScrubPage: Int?
    /// The finger lifted during a scrub's turn: the scrub ends once the turn does (`moved`).
    var endsScrubAfterTurn: Bool?
    /// A jump or a new layout is ending the scrub: it ends at once, where it is.
    var isInterruptingScrub = false
    #if DEBUG
        /// The paged scrub bench (`-NHPagedBenchScrub 1`), while it runs.
        var pagedBench: PagedScrubBench?
    #endif

    /// Holds the page view: a scroll view that never scrolls, with its top edge effect
    /// hidden (the top bar has no background, blur or edge effect, its glass buttons floating
    /// over the page as in Photos, PLAN 10, 2026-11-29). It once gave the system's bottom bar
    /// its edge effect; the reader's bottom bar is now its own glass bar with none (design.md
    /// §1.2), and it stays because the page view's hierarchy is built on it.
    private let pageContainer = UIScrollView()

    static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Reader")

    init(reader: ReaderModel, turn: PageTurn) {
        self.reader = reader
        self.turn = turn
        pageController = Self.makePageController(turn)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("PagedReaderController is not decoded from archives")
    }

    isolated deinit {
        for task in reading.values { task.cancel() }
        fitting?.cancel()
    }

    /// The page on screen.
    var current: PageViewController? {
        pageController.viewControllers?.first as? PageViewController
    }

    /// The footers' color: the text's, faded only as far as WCAG AA allows, and not at all
    /// under Increase Contrast (`ReaderPalette.footerText`).
    var footerColor: UIColor {
        guard let palette = style?.palette else { return .secondaryLabel }
        return palette.footerText(increasedContrast: traitCollection.accessibilityContrast == .high).uiColor
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = pageColor
        pageContainer.isScrollEnabled = false
        pageContainer.contentInsetAdjustmentBehavior = .never
        pageContainer.showsVerticalScrollIndicator = false
        if #available(iOS 26, *) { pageContainer.topEdgeEffect.isHidden = true }
        view.addSubview(pageContainer)
        installGestures()
        install(pageController)
        registerForTraitChanges([UITraitDisplayScale.self]) { (controller: PagedReaderController, _) in
            controller.fitBackdrop()
        }
        // The fingers on the pages, for auto-follow (requests-6 decision 48).
        view.addGestureRecognizer(SurfaceTouchRecognizer { [weak reader] began, ended in
            reader?.surfaceTouches(began: began, ended: ended)
        })
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        pageContainer.frame = view.bounds
        pageContainer.contentSize = view.bounds.size
        pageController.view.frame = pageContainer.bounds
        updateGeometry()
    }

    /// A page view that curls sets no page while the view changes size (a rotation, a
    /// window resized: `setViewControllers` leaves the old page on screen, seen on the iPad
    /// simulator, iOS 27), so the page cut for the old size would stay, its column off
    /// center or past the edge. Its new layout waits for the change's end instead: for the
    /// last one's, when another began before it ended (a page set at the first one's end
    /// would fall inside the next, and the next's end would find the geometry unchanged).
    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        guard turn == .curl else { return }
        sizeChanges += 1
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            guard let self else { return }
            sizeChanges -= 1
            updateGeometry()
        }
    }

    /// The top bar came or went too: what it covers is not on screen (requests-6 decision 54).
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateGeometry()
        if isAttached { reader.surfaceVisibleTextChanged() }
    }

    // MARK: - Page turn style

    /// A page view for a page turn: pages that slide (and none, which turns them without
    /// animation and without dragging, `PagedReaderController+Turning`), or that curl.
    private static func makePageController(_ turn: PageTurn) -> UIPageViewController {
        let controller: UIPageViewController
        if turn == .curl {
            controller = UIPageViewController(
                transitionStyle: .pageCurl, navigationOrientation: .horizontal,
                options: [.spineLocation: NSNumber(value: UIPageViewController.SpineLocation.min.rawValue)])
        } else {
            controller = UIPageViewController(
                transitionStyle: .scroll, navigationOrientation: .horizontal, options: [.interPageSpacing: 0])
        }
        return controller
    }

    private func install(_ controller: UIPageViewController) {
        controller.dataSource = turn == .none ? nil : self
        controller.delegate = self
        addChild(controller)
        controller.view.frame = pageContainer.bounds
        pageContainer.addSubview(controller.view)
        controller.didMove(toParent: self)
        // The reader's own tap turns pages at the edges and shows the controls in the
        // middle; the curl's tap would turn a page on every tap.
        for recognizer in controller.gestureRecognizers where recognizer is UITapGestureRecognizer {
            recognizer.isEnabled = false
        }
        for swipe in swipes { swipe.isEnabled = turn == .none }
    }

    /// Another page turn: a new page view, at the same page.
    func setTurn(_ turn: PageTurn) {
        guard turn != self.turn else { return }
        self.turn = turn
        let shown = current
        pageController.willMove(toParent: nil)
        pageController.view.removeFromSuperview()
        pageController.removeFromParent()
        pageController = Self.makePageController(turn)
        // The new page view turns nothing yet: a turn the old one was making (read-along's,
        // a finger's) does not hold up the next.
        isAnimatingTurn = false
        isUserTurning = false
        guard isViewLoaded else { return }
        install(pageController)
        guard let shown else { return }
        let page = makePage(shown.target)
        page.keepsAnchor = shown.keepsAnchor
        pageController.setViewControllers([page], direction: .forward, animated: false)
        makeAhead()
        // A layout put off for a finger's turn on the old page view.
        layOutDeferred()
    }

    // MARK: - Layout

    func setStyle(_ style: ReaderTextStyle) {
        guard style != self.style else { return }
        let keepsPages = self.style?.laysOutLike(style) == true
        self.style = style
        if !updateGeometry() { layOutAgain(keepingPages: keepsPages) }
    }

    /// The page's geometry from the view's size, the window's safe area and the margins; a
    /// change lays the chapters out again. True when it changed.
    @discardableResult
    private func updateGeometry() -> Bool {
        guard let style, isViewLoaded, sizeChanges == 0, let window = view.window, view.bounds.width > 0,
            view.bounds.height > 0
        else {
            return false
        }
        let geometry = PageGeometry(size: view.bounds.size, safeArea: textInsets(in: window), margin: style.horizontalMargin)
        guard geometry != self.geometry else { return false }
        self.geometry = geometry
        reader.texts.setPage(geometry.spec, scale: traitCollection.displayScale)
        fitBackdrop()
        reader.practiceLayoutReady(geometry.spec)
        layOutAgain()
        return true
    }

    /// Sets and lays out the chapters anew (another style or geometry) and shows the
    /// reader's place on a page of the new layout, which begins with its line; the page
    /// before stays on screen until that page can be drawn. The first layout, as the book
    /// opens, is laid out from the chapter's start like any other. With `keepingPages` (only
    /// the colors changed) the engine stays, and every chapter comes back with its pages as
    /// they were. Waits while a finger is turning a page.
    func layOutAgain(keepingPages: Bool = false) {
        // A scrub ends first, saved, before its pages go.
        interruptScrub()
        guard !isUserTurning else {
            deferredLayout.ask(keepingPages: keepingPages)
            return
        }
        deferredLayout = DeferredLayout()
        ahead = []
        let isFirst = current?.shown == nil
        layoutCount += 1
        if !keepingPages { engine = PageLayoutEngine() }
        for chapter in chapters.values { chapter.cancel() }
        chapters = [:]
        for task in reading.values { task.cancel() }
        reading = [:]
        guard let anchor else { return }
        go(
            to: .containing(chapter: anchor.chapterIndex, offset: anchor.utf16Offset), direction: .forward,
            animated: false, keepsAnchor: true, layoutAnchor: isFirst ? 0 : anchor.utf16Offset)
    }

    /// Reads, sets and lays out a chapter around `anchor`, unless it is already, or being.
    /// While the books' list has not arrived (an App Shortcut at a cold start) the chapter
    /// count is not known: the chapter is read anyway, and one past the end fails unseen.
    func prepareChapter(_ index: Int, around anchor: Int) {
        guard chapters[index] == nil, reading[index] == nil, let style, let spec = geometry?.spec, index >= 0,
            reader.chapterCount == 0 || index < reader.chapterCount
        else { return }
        let layout = layoutCount
        let texts = reader.texts
        reading[index] = Task { [weak self] in
            let result: Result<ReaderChapter, BookTextError>
            do throws(BookTextError) {
                // Nil: the style changed meanwhile, and this layout with it.
                guard let chapter = try await texts.chapter(index, style: style) else { return }
                result = .success(chapter)
            } catch {
                result = .failure(error)
            }
            self?.chapterRead(result, index: index, layout: layout, spec: spec, around: anchor)
        }
    }

    /// A chapter read for a layout: laid out, or its failure shown when a page waits for it.
    private func chapterRead(
        _ result: Result<ReaderChapter, BookTextError>, index: Int, layout: Int, spec: PageSpec, around anchor: Int
    ) {
        guard layout == layoutCount else { return }
        reading[index] = nil
        switch result {
        case .success(let chapter):
            let pages = ChapterPages(chapter)
            chapters[index] = pages
            // The chapter on screen became another text (decision 121): pages the engine kept
            // for that text from an earlier time were cut around the place of then.
            let afresh = current?.shown.map { PagedTextChange.cutsAnew(chapter, replacing: $0.chapter.chapter) } ?? false
            pages.paginate(with: engine, in: spec, around: anchor, afresh: afresh) { [weak self] pages in
                self?.paginationChanged(pages)
            }
        case .failure(let error):
            let isAwaited = current?.target.chapter == index || waiting?.page.target.chapter == index
            if isAwaited, isAttached { reader.failed(error) }
        }
    }

    /// More of a chapter's pages are known: pages waiting for them are drawn, and every
    /// page of the chapter shows its number.
    private func paginationChanged(_ chapter: ChapterPages) {
        guard chapters[chapter.index] === chapter else { return }
        for page in pages.allObjects where page.target.chapter == chapter.index {
            let wasShown = page.shown != nil
            guard page.resolve(), !wasShown, page === current else { continue }
            currentPageResolved()
        }
        if let waiting, waiting.page.shown != nil {
            self.waiting = nil
            present(waiting.page, direction: waiting.direction, animated: waiting.animated)
        }
        // More of the chapter on screen is known: the scrubber's scale and VoiceOver's
        // position follow.
        if isAttached, current?.shown?.chapter === chapter { reader.surfaceSpanChanged(scrubSpan()) }
    }

    /// The chapter on screen and the ones on either side are kept and laid out ahead; the
    /// others go, unless a page alive shows them.
    func keepChapters(around index: Int) {
        prepareChapter(index + 1, around: 0)
        prepareChapter(index - 1, around: 0)
        let alive = Set(pages.allObjects.map(\.target.chapter))
        for (other, chapter) in chapters where abs(other - index) > 1 && !alive.contains(other) {
            chapter.cancel()
            chapters[other] = nil
        }
        // So do the chapters still being read: one that is no longer near is not waited
        // for (it may wait for the book's replacements without end, decision 121), except
        // the chapter of a jump on its way.
        let awaited = waiting?.page.target.chapter
        for (other, task) in reading where abs(other - index) > 1 && !alive.contains(other) && other != awaited {
            task.cancel()
            reading[other] = nil
        }
    }

    /// The layout asked for while a finger turned a page, now that it is let go.
    func layOutDeferred() {
        guard !awaitsNewTextPlace, let keepingPages = deferredLayout.keepsPages else { return }
        layOutAgain(keepingPages: keepingPages)
    }

    // MARK: - Pages

    /// A page for `target`, drawn now if its chapter is laid out that far, with the
    /// sentence read aloud marked. A chapter not laid out yet is laid out from its start,
    /// or around `layoutAnchor` for a new layout.
    func makePage(_ target: PageTarget, layoutAnchor: Int = 0) -> PageViewController {
        let start = CACurrentMediaTime()
        let page = PageViewController(target: target, host: self)
        pages.add(page)
        page.loadViewIfNeeded()
        page.canvas.marksMayFollow = turn != .curl
        page.setBackground(pageColor, backdrop: backdrop)
        page.setListening(listening)
        page.setFooterHidden(chrome.hidesFooter, animated: false)
        prepareChapter(target.chapter, around: layoutAnchor)
        page.resolve()
        // The same page may be alive already, made ahead: its bitmap is this one's too.
        for other in pages.allObjects where other !== page && page.canvas.adopt(from: other.canvas) { break }
        let milliseconds = (CACurrentMediaTime() - start) * 1000
        Self.logger.debug(
            "Page made: \(milliseconds, format: .fixed(precision: 2)) ms on the main thread, laid out: \(page.shown != nil)")
        return page
    }

    /// The next and the previous page are drawn while the reader reads the one shown, so a turn
    /// to either finds its bitmap ready (`makePage`). A sliding page view keeps its neighbors
    /// itself, but none while scrubbing; the other page turns ask for a page only as they turn
    /// to it. A slow scrub goes from page to page, so its next one is ready too; a fast one
    /// passes over them.
    func makeAhead() {
        guard turn != .slide || isScrubbing, let current, current.shown != nil else {
            ahead = []
            return
        }
        let kept = ahead
        ahead = [target(after: current), target(before: current)].compactMap(\.self).map { target in
            kept.first { $0.shows(target, in: chapters) } ?? makePage(target)
        }
    }

    func setListening(_ sentence: ListeningMark?) {
        listening = sentence
        for page in pages.allObjects { page.setListening(sentence) }
    }

    func setBackground(_ color: UIColor, picture: UIImage?) {
        pageColor = color
        if picture?.cgImage !== backdrop?.picture { backdrop = picture?.cgImage.map { PageBackdrop($0) } }
        if isViewLoaded { view.backgroundColor = color }
        for page in pages.allObjects { page.setBackground(color, backdrop: backdrop) }
        fitBackdrop()
    }

    /// Crops and scales the theme's picture to the pages' size once, off the main actor, for
    /// every page drawn from then on; a page drawn before scales the whole picture itself.
    private func fitBackdrop() {
        fitting?.cancel()
        fitting = nil
        let scale = max(traitCollection.displayScale, 1)
        guard let whole = backdrop, let size = geometry?.spec.size, !whole.isFitted(to: size, scale: scale) else { return }
        fitting = Task { [weak self] in
            let fitted = await Self.fitted(whole, to: size, scale: scale)
            guard let fitted, let self, !Task.isCancelled else { return }
            backdrop = fitted
            for page in pages.allObjects { page.setBackground(pageColor, backdrop: fitted) }
        }
    }

    @concurrent
    private nonisolated static func fitted(_ backdrop: PageBackdrop, to size: CGSize, scale: CGFloat) async -> PageBackdrop? {
        Task.isCancelled ? nil : backdrop.fitted(to: size, scale: scale)
    }

    // MARK: - Over the text

    func setChrome(_ chrome: ReaderChrome) {
        let old = self.chrome
        self.chrome = chrome
        if chrome.hidesFooter != old.hidesFooter {
            for page in pages.allObjects { page.setFooterHidden(chrome.hidesFooter, animated: true) }
        }
        let insetMoved = chrome.barsPinned && chrome.pinnedBottomInset != old.pinnedBottomInset
        if chrome.barsPinned != old.barsPinned || insetMoved { updateGeometry() }
    }

    // MARK: - Memory

    /// Only the page on screen and its chapter stay; the page view forgets the pages it
    /// kept beside it, which are made again as the next turn asks for them. The chapter of a
    /// page waiting to be shown (a jump still being read) stays too, so it still arrives.
    func releaseMemory() {
        ahead = []
        let kept = Set([current?.target.chapter, waiting?.page.target.chapter].compactMap(\.self))
        for (index, chapter) in chapters where !kept.contains(index) {
            chapter.cancel()
            chapters[index] = nil
        }
        for (index, task) in reading where !kept.contains(index) {
            task.cancel()
            reading[index] = nil
        }
        if let current, !isUserTurning, !isAnimatingTurn {
            pageController.setViewControllers([current], direction: .forward, animated: false)
        }
    }

    func memoryReturned() {
        guard let chapter = current?.shown?.chapter.index else { return }
        keepChapters(around: chapter)
        makeAhead()
    }
}

/// The pages of a chapter whose text changed under the reader (decision 121).
///
/// A change of the book's text keeps the layout engine (`textChanged(at:)`), which keys a
/// chapter's pages by its text: a chapter no text replacement touched comes back with the
/// very pages it had, so the page on screen stays as it is. The engine hands kept pages
/// back whatever place they were cut around, though, and a text can come back: a
/// replacement turned off and on again shows a text whose pages were kept from before, cut
/// around the place of then, and the line at the top of the page would land in a page's
/// middle. So when the chapter on screen is replaced by another text, that text is cut anew
/// around the reader's place, as its first layout was.
enum PagedTextChange {
    /// Whether `read`, a chapter read for the current layout, is cut anew rather than taken
    /// from the pages kept for its text: when it replaces `shown`, the chapter of the page
    /// on screen, with a text set otherwise (`ReaderChapter.isSetLike`). Another chapter,
    /// and the same text again (other colors, a replacement that matched nothing here), keep
    /// their pages.
    static func cutsAnew(_ read: ReaderChapter, replacing shown: ReaderChapter) -> Bool {
        read.index == shown.index && !shown.isSetLike(read)
    }
}

/// The layouts a paged reader puts off while a finger turns a page, done as one when it is let
/// go: it keeps the pages (`layOutAgain(keepingPages:)`, only the colors changed) when every
/// one of them did, so a theme changed mid-turn does not cut the chapter's pages anew.
struct DeferredLayout: Equatable {
    /// Nil while none is put off.
    private(set) var keepsPages: Bool?

    mutating func ask(keepingPages: Bool) {
        keepsPages = (keepsPages ?? true) && keepingPages
    }
}
