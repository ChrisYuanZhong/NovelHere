import CoreModel
import ReaderLayout
import UIKit

/// One page of the paged reader (PLAN 4.5): its canvas (the theme's page and the page's text,
/// drawn by ReaderLayout) and its footer. It is made for a `PageTarget` and shows the
/// theme's page alone until its chapter is laid out that far, then its text (`resolve`);
/// a page, once shown, never changes: a new layout makes new pages.
///
/// The page marks the sentence read aloud, a search hit for a moment, and a long-pressed
/// selection with its menu (`PageViewController+Selection`). It decodes the pictures it shows
/// itself, through the reader's `ChapterTextLoader`, and draws them as they come.
final class PageViewController: UIViewController {
    /// A page laid out: its chapter, its place in the chapter's text, and its lines.
    struct ShownPage {
        let chapter: ChapterPages
        let page: Page
        let frame: PageFrame

        var position: TextPosition {
            TextPosition(chapterIndex: chapter.index, utf16Offset: page.range.lowerBound)
        }

        /// The first and the last character on the page.
        var visibleOffsets: ClosedRange<Int> {
            page.range.lowerBound...max(page.range.lowerBound, page.range.upperBound - 1)
        }

        /// The page shows this character; the chapter's end is on its last page.
        func holds(_ offset: Int) -> Bool {
            page.range.contains(offset)
                || (offset >= chapter.chapter.text.length && page.range.upperBound == chapter.chapter.text.length)
        }
    }

    let target: PageTarget
    private(set) weak var host: PagedReaderController?
    private(set) var shown: ShownPage?
    /// The reader's place stays where it was put when this page came up for it (a jump or a
    /// new layout), rather than moving to the page's first character.
    var keepsAnchor = false
    let canvas = PageCanvasView()
    private let footer = PageFooterView()
    private var unmarking: Task<Void, Never>?
    private var picturesLoad: Task<Void, Never>?

    // The selection and its menu (PageViewController+Selection).
    var selection: ReaderSelection?
    var closedSelection: ClosedSelection?
    lazy var sentenceMenu = UIEditMenuInteraction(delegate: self)
    /// Counts the menus presented: only the latest one's going clears the selection.
    var menuCount = 0
    /// The menu is up and was not closed by the reader itself (a turn, a jump).
    var isMenuUp = false
    /// Where a long-press that made a selection is, until its menu comes up.
    var pressPoint: CGPoint?

    /// How long a search hit stays marked.
    private static let markDuration = Duration.seconds(2)

    init(target: PageTarget, host: PagedReaderController) {
        self.target = target
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("PageViewController is not decoded from archives")
    }

    isolated deinit {
        unmarking?.cancel()
        picturesLoad?.cancel()
    }

    override func loadView() {
        view = canvas
        canvas.addSubview(footer)
        canvas.addInteraction(sentenceMenu)
        canvas.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(longPressed)))
        canvas.turn = { [weak self] forward in self?.host?.accessibilityTurn(forward: forward) ?? false }
        canvas.perform = { [weak self] action, offset in self?.performForVoiceOver(action, at: offset) ?? false }
        canvas.markColors = host?.markColors
        // Increase Contrast shows the footer in the text's own color.
        registerForTraitChanges([UITraitAccessibilityContrast.self]) { (page: PageViewController, _) in
            page.updateFooter()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        footer.frame = host?.geometry?.footer ?? .zero
    }

    // MARK: - Showing

    /// Shows the page once its chapter is laid out that far, and keeps its number current
    /// as the rest is. True when the page is shown.
    @discardableResult
    func resolve() -> Bool {
        if shown == nil, let host, let chapter = host.chapters[target.chapter], let pagination = chapter.pagination,
            let index = target.pageIndex(in: pagination), let spec = host.geometry?.spec
        {
            let page = pagination.pages[index]
            let frame = PageFrame(text: chapter.chapter.text, page: page, spec: spec)
            shown = ShownPage(chapter: chapter, page: page, frame: frame)
            canvas.page = (frame, chapter.chapter.text)
            loadPictures(of: frame)
        }
        updateFooter()
        return shown != nil
    }

    /// The page's pictures, decoded off the main actor at the size the page draws them
    /// (`ChapterTextLoader.decodedPixels`) and drawn as each comes.
    private func loadPictures(of frame: PageFrame) {
        guard !frame.pictures.isEmpty, let host, let limit = host.style?.imageMaxPixels else { return }
        let scale = view.traitCollection.displayScale
        let sizes = Dictionary(
            frame.pictures.map { ($0.name, ChapterTextLoader.decodedPixels(drawing: $0.rect.size, scale: scale, limit: limit)) },
            uniquingKeysWith: max)
        let texts = host.reader.texts
        picturesLoad = Task { [weak self] in
            for (name, maxPixels) in sizes.sorted(by: { $0.key < $1.key }) {
                guard let image = await texts.picture(named: name, maxPixels: maxPixels) else { continue }
                guard let self, !Task.isCancelled else { return }
                canvas.pictures[name] = image
            }
        }
    }

    /// The page's number in its chapter: known once the pages before it are, the count once
    /// all are.
    private func updateFooter() {
        guard let shown, let host, let pagination = shown.chapter.pagination else { return }
        let index = pagination.pages.firstIndex { $0.range == shown.page.range }
        let number = pagination.pages.first?.range.lowerBound == 0 ? index.map { $0 + 1 } : nil
        footer.show(
            title: shown.chapter.chapter.title, page: number, of: pagination.isComplete ? pagination.pages.count : nil,
            color: host.footerColor)
    }

    /// The footer gives way to the reader's bars and to 回到朗读位置 (`ReaderChrome`).
    func setFooterHidden(_ hidden: Bool, animated: Bool) {
        let alpha: CGFloat = hidden ? 0 : 1
        guard footer.alpha != alpha else { return }
        guard animated, !UIAccessibility.isReduceMotionEnabled else {
            footer.alpha = alpha
            return
        }
        UIView.animate(withDuration: 0.2) { self.footer.alpha = alpha }
    }

    /// The page is drawn from the chapter's current layout and is the one `target` comes to.
    func shows(_ target: PageTarget, in chapters: [Int: ChapterPages]) -> Bool {
        guard let shown, chapters[target.chapter] === shown.chapter else { return false }
        switch target {
        case .containing(_, let offset): return shown.holds(offset)
        case .last: return shown.page.range.upperBound == shown.chapter.chapter.text.length
        }
    }

    /// "Page n of N", for VoiceOver as the page turns; nil while the number is not known.
    var pageAnnouncement: String? {
        guard let shown, let pagination = shown.chapter.pagination, pagination.pages.first?.range.lowerBound == 0,
            let index = pagination.pages.firstIndex(where: { $0.range == shown.page.range })
        else { return nil }
        guard pagination.isComplete else { return String(localized: "Page \(index + 1)") }
        return String(localized: "Page \(index + 1) of \(pagination.pages.count)")
    }

    /// The theme's page, and the footer in its text's color.
    func setBackground(_ color: UIColor, picture: CGImage?) {
        canvas.pageColor = color
        canvas.picture = picture
        updateFooter()
    }

    // MARK: - Marks

    func setListening(_ sentence: ListeningMark?) {
        let marks = PageMarks(listening: sentence, chapter: target.chapter)
        canvas.marks.listening = marks.listening
        canvas.marks.listeningIsPaused = marks.listeningIsPaused
    }

    /// An action of the sentence menu, from VoiceOver (`PageCanvasView.perform`), on the
    /// sentence at `offset`: VoiceOver cannot long-press a sentence of its choosing.
    private func performForVoiceOver(_ action: SentenceAction, at offset: Int) -> Bool {
        guard let shown, let host, host.current === self,
            let selection = ReaderSelection.pressed(at: offset, in: shown.chapter.chapter, previous: nil)
        else { return false }
        host.reader.perform(action, on: selection, in: shown.chapter.chapter)
        return true
    }

    /// Marks a search hit for a moment.
    func flash(_ range: Range<Int>) {
        unmarking?.cancel()
        canvas.marks.mark = range
        unmarking = Task { [weak self] in
            try? await Task.sleep(for: Self.markDuration)
            guard let self, !Task.isCancelled else { return }
            canvas.marks.mark = nil
        }
    }
}
