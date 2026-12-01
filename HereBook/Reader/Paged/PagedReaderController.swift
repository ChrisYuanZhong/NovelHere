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
final class PagedReaderController: UIViewController {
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
    private(set) var picture: CGImage?
    /// Every page made and alive: the one shown, those the page view keeps beside it, and
    /// one waiting.
    let pages = NSHashTable<PageViewController>.weakObjects()
    /// A finger is turning a page.
    var isUserTurning = false
    /// A turn of the reader's own (a tap, following the voice) is animating.
    var isAnimatingTurn = false
    /// A layout asked for while a finger was turning a page, done when it is let go.
    var needsLayout = false
    /// A VoiceOver turn: the next page shown says its number.
    var announcesPage = false
    /// A tap's turn asked for during a turn's animation, made when it ends (forward or
    /// back): quick taps are not lost to a page curl's longer animation.
    var queuedTurn: Bool?
    /// An explicit reveal (回到朗读位置, Play, Read from Here) asked for while a page turned:
    /// made, to the sentence read aloud then, as soon as the turn ends (requests-6 decision 53).
    var owesReveal = false
    /// What lies over the text (`ReaderChrome`).
    private(set) var chrome = ReaderChrome()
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
        /// The paged scrub bench (`-HBPagedBenchScrub 1`), while it runs.
        var pagedBench: PagedScrubBench?
    #endif

    /// Holds the page view. A scroll view that never scrolls. It once gave the system's
    /// bottom bar its edge effect; the reader's bottom bar is now its own glass bar floating
    /// with no edge effect (design.md §1.2), and this stays because the page view's
    /// hierarchy is built on it. Its top edge effect is hidden: the top bar has no
    /// background, blur or edge effect, its glass buttons floating over the page as in
    /// Photos (PLAN 10, 2026-11-29).
    private let barEdge = UIScrollView()

    static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "Reader")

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
    }

    /// The page on screen.
    var current: PageViewController? {
        pageController.viewControllers?.first as? PageViewController
    }

    /// The model drives this surface while it is the one on screen.
    var isAttached: Bool { reader.surface === self }

    /// The footers' color: the text's, faded only as far as WCAG AA allows, and not at all
    /// under Increase Contrast (`ReaderPalette.footerText`).
    var footerColor: UIColor {
        guard let palette = style?.palette else { return .secondaryLabel }
        return palette.footerText(increasedContrast: traitCollection.accessibilityContrast == .high).uiColor
    }

    /// The colors of the sentence read aloud, a search hit and a selection on this theme.
    var markColors: ReaderMarkColors? { style.map { ReaderMarkColors($0.palette) } }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = pageColor
        barEdge.isScrollEnabled = false
        barEdge.contentInsetAdjustmentBehavior = .never
        barEdge.showsVerticalScrollIndicator = false
        barEdge.topEdgeEffect.isHidden = true
        view.addSubview(barEdge)
        installGestures()
        install(pageController)
        // The fingers on the pages, for auto-follow (requests-6 decision 48).
        view.addGestureRecognizer(SurfaceTouchRecognizer { [weak reader] began, ended in
            reader?.surfaceTouches(began: began, ended: ended)
        })
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        barEdge.frame = view.bounds
        barEdge.contentSize = view.bounds.size
        pageController.view.frame = barEdge.bounds
        updateGeometry()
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
        controller.view.frame = barEdge.bounds
        barEdge.addSubview(controller.view)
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
        guard isViewLoaded else { return }
        install(pageController)
        guard let shown else { return }
        let page = makePage(shown.target)
        page.keepsAnchor = shown.keepsAnchor
        pageController.setViewControllers([page], direction: .forward, animated: false)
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
        guard let style, isViewLoaded, let window = view.window, view.bounds.width > 0, view.bounds.height > 0 else {
            return false
        }
        let geometry = PageGeometry(size: view.bounds.size, safeArea: textInsets(in: window), margin: style.horizontalMargin)
        guard geometry != self.geometry else { return false }
        self.geometry = geometry
        layOutAgain()
        return true
    }

    /// The window's safe area, which the text stays inside whether the bars show or not
    /// (showing them never moves the text); while they stay shown (VoiceOver), the view's
    /// own, which leaves the top bar out too, and the bottom bar's measured height (it
    /// floats over this view and leaves its safe area alone).
    private func textInsets(in window: UIWindow) -> UIEdgeInsets {
        guard chrome.barsPinned else { return window.safeAreaInsets }
        let own = view.safeAreaInsets
        let windows = window.safeAreaInsets
        return UIEdgeInsets(
            top: max(own.top, windows.top), left: max(own.left, windows.left),
            bottom: max(own.bottom, windows.bottom, chrome.pinnedBottomInset), right: max(own.right, windows.right))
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
            needsLayout = true
            return
        }
        needsLayout = false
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
            pages.paginate(with: engine, in: spec, around: anchor) { [weak self] pages in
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
        page.setBackground(pageColor, picture: picture)
        page.setListening(listening)
        page.setFooterHidden(chrome.hidesFooter, animated: false)
        prepareChapter(target.chapter, around: layoutAnchor)
        page.resolve()
        let milliseconds = (CACurrentMediaTime() - start) * 1000
        Self.logger.debug(
            "Page made: \(milliseconds, format: .fixed(precision: 2)) ms on the main thread, laid out: \(page.shown != nil)")
        return page
    }

    func setListening(_ sentence: ListeningMark?) {
        listening = sentence
        for page in pages.allObjects { page.setListening(sentence) }
    }

    func setBackground(_ color: UIColor, picture: UIImage?) {
        pageColor = color
        self.picture = picture?.cgImage
        if isViewLoaded { view.backgroundColor = color }
        for page in pages.allObjects { page.setBackground(color, picture: self.picture) }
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
    /// kept beside it, which are made again as the next turn asks for them.
    func releaseMemory() {
        let shownChapter = current?.target.chapter
        for (index, chapter) in chapters where index != shownChapter {
            chapter.cancel()
            chapters[index] = nil
        }
        for (index, task) in reading where index != shownChapter {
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
    }
}
