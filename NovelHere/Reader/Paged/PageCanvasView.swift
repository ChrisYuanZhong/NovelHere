import OSLog
import ReaderLayout
import UIKit

/// A page's surface: the theme's page, opaque, and the page's text drawn with ReaderLayout
/// (`PageFrame.image`) over its marks, with its pictures once decoded; the theme's color
/// alone while the page is not laid out yet. No glass and nothing translucent on it, which
/// keeps page turns smooth.
///
/// The page is one bitmap, the layer's contents, drawn off the main actor: rasterizing a page
/// takes longer than a frame, so a turn that drew its page as it began dropped frames. The
/// pages beside the one shown are drawn while the reader reads. Marks or pictures that change
/// draw the page again, the bitmap shown staying until the new one is ready; a new drawing
/// cancels the one before it. Only a page that comes on screen with no bitmap of its text as
/// it is now is drawn on the main actor (`drawIfNeeded`), so no turn brings up a blank page or
/// old text. There is no `draw(_:)`, which would keep a second bitmap.
///
/// For VoiceOver it is one element that reads its page (`UIAccessibilityReadingContent`,
/// line by line or the whole page) and turns the page when VoiceOver finishes reading it
/// or on a three-finger swipe (`accessibilityScroll`). The sentence menu's actions are its
/// custom actions, on the sentence of the line VoiceOver read last (the page's first
/// until it has read one).
final class PageCanvasView: UIView {
    /// A page laid out: its lines, the text they are of and the page's measures, from which
    /// the lines are laid out again off the main actor.
    struct LaidOutPage {
        let frame: PageFrame
        let text: ChapterText
        let spec: PageSpec
    }

    /// The page's lines and the text they are of; nil while the page is not laid out.
    var page: LaidOutPage? {
        didSet {
            layer.contents = nil
            drawn = nil
            isAccessibilityElement = page != nil
            lastReadLine = 0
            update()
        }
    }

    /// What is marked in the page's chapter; the page is drawn again only when what it
    /// shows of them changes (`PageMarks.clipped(to:)`): each sentence read aloud would
    /// otherwise redraw every live page of its chapter.
    var marks = PageMarks() {
        didSet { if marks != oldValue { update() } }
    }

    /// The theme's colors for the marks (`ReaderMarkColors`).
    var markColors: ReaderMarkColors? {
        didSet { if markColors != oldValue { update() } }
    }

    /// The page's pictures decoded so far, by name (`PagePicture.name`).
    private(set) var pictures: [String: CGImage] = [:]

    /// A sentence menu action from VoiceOver on the sentence at an offset; answers whether
    /// it was done.
    var perform: ((_ action: SentenceAction, _ offset: Int) -> Bool)?
    /// The line VoiceOver last asked for (`accessibilityContent(forLineNumber:)`).
    private var lastReadLine = 0

    /// The theme's picture, drawn filling the page. The same picture fitted to the page's size
    /// (`PageBackdrop.fitted`) looks the same: the page is not drawn again for it.
    var backdrop: PageBackdrop? {
        didSet { if backdrop?.picture !== oldValue?.picture { update() } }
    }

    /// The theme's color, shown alone while the page is not laid out.
    var pageColor: UIColor = .systemBackground {
        didSet { backgroundColor = pageColor }
    }

    /// The reader's view, whose screen the page is drawn for: a page made ahead is not on a
    /// screen itself yet, and one drawn for another scale would be drawn again as it comes.
    weak var screenSource: UIView?

    /// The page is on screen, or coming on it: it always shows its text.
    var isOnScreen = false {
        didSet { if isOnScreen { drawIfNeeded() } }
    }

    /// A page coming on screen with a bitmap right but for its marks (the voice went on to its
    /// first sentence, which is what turns the page) shows it and gets the marks a moment later,
    /// as a page on screen does. Not where the turn shows a picture of the page taken as it
    /// starts (the curl): the marks would come only as it ends.
    var marksMayFollow = false

    /// A three-finger swipe or the end of VoiceOver's reading: true for the next page.
    /// Answers whether the page turned.
    var turn: ((_ forward: Bool) -> Bool)?

    /// What the bitmap shown was drawn from; nil without one.
    private var drawn: Drawing?
    private var rendering: Task<Void, Never>?
    /// Counts the drawings asked for: only the latest one's bitmap is shown.
    private var renderCount = 0

    private static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Reader")

    init() {
        super.init(frame: .zero)
        isOpaque = true
        // A bitmap keeps its size while the view changes its own (a rotation), until the new
        // layout's page comes.
        contentMode = .topLeft
        accessibilityTraits = [.staticText, .causesPageTurn]
        // The sentence read aloud is underlined under more contrast (`ReaderMarkColors`); the
        // bitmap is of the screen's pixels and colors.
        registerForTraitChanges([
            UITraitAccessibilityContrast.self, UITraitDisplayScale.self, UITraitDisplayGamut.self,
        ]) { (canvas: PageCanvasView, _) in
            canvas.update()
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(differentiationChanged),
            name: UIAccessibility.differentiateWithoutColorDidChangeNotification, object: nil)
    }

    @objc private func differentiationChanged() {
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("PageCanvasView is not decoded from archives")
    }

    isolated deinit {
        rendering?.cancel()
    }

    func addPicture(_ image: CGImage, named name: String) {
        guard pictures[name] !== image else { return }
        pictures[name] = image
        update()
    }

    // MARK: - Drawing

    /// Everything the page's bitmap is drawn from.
    private struct Drawing {
        let page: LaidOutPage
        /// Those on the page.
        let marks: PageMarks
        let markColors: ReaderMarkColors?
        let underlinesListening: Bool
        let pictures: [String: CGImage]
        let backdrop: PageBackdrop?
        let scale: CGFloat
        let wideColor: Bool

        /// The two bitmaps are the same, or would be with the same marks (`ignoringMarks`).
        func looksLike(_ other: Drawing, ignoringMarks: Bool = false) -> Bool {
            isOfSamePage(as: other.page) && (ignoringMarks || marks == other.marks) && markColors == other.markColors
                && underlinesListening == other.underlinesListening && scale == other.scale && wideColor == other.wideColor
                && backdrop?.picture === other.backdrop?.picture && pictures.count == other.pictures.count
                && pictures.allSatisfy { other.pictures[$0.key] === $0.value }
        }

        func isOfSamePage(as other: LaidOutPage) -> Bool {
            page.text === other.text && page.frame.page == other.frame.page && page.spec == other.spec
        }

        /// The marks in the theme's colors (`PageMarks.highlights`).
        var highlights: [PageHighlight] {
            markColors.map { marks.highlights($0, underlinesListening: underlinesListening) } ?? []
        }
    }

    /// What the page shows now; nil while it is not laid out.
    private var drawing: Drawing? {
        page.map { page in
            let traits = screenSource?.traitCollection ?? traitCollection
            return Drawing(
                page: page, marks: marks.clipped(to: page.frame.page.range), markColors: markColors,
                underlinesListening: ReaderMarkColors.underlinesListening(in: traits), pictures: pictures,
                backdrop: backdrop, scale: max(traits.displayScale, 1),
                wideColor: traits.displayGamut == .P3)
        }
    }

    /// Something the page is drawn from may have changed: drawn again if it did, off the main
    /// actor unless the screen would show no text meanwhile.
    private func update() {
        cancelRendering()
        guard let drawing, drawn?.looksLike(drawing) != true else { return }
        if isOnScreen, drawn == nil { drawNow(drawing) } else { render(drawing) }
    }

    /// The page is about to be on screen: drawn on the spot unless its bitmap is there and
    /// shows it as it is now, or all but its marks (`marksMayFollow`), already being drawn.
    func drawIfNeeded() {
        guard let drawing, drawn?.looksLike(drawing) != true else { return }
        if marksMayFollow, rendering != nil, drawn?.looksLike(drawing, ignoringMarks: true) == true { return }
        cancelRendering()
        drawNow(drawing)
    }

    /// Takes the bitmap (and the decoded pictures) of another view of the same page, made
    /// ahead, when it shows what this one does (or all but its marks, `marksMayFollow`, which
    /// this one is drawing); the two then share it. Whether it did.
    @discardableResult
    func adopt(from other: PageCanvasView) -> Bool {
        guard let page, let theirs = other.drawn, theirs.isOfSamePage(as: page) else { return false }
        if pictures.isEmpty { pictures = other.pictures }
        guard let drawing, let contents = other.layer.contents else { return false }
        if theirs.looksLike(drawing) {
            cancelRendering()
            show(contents, of: drawing)
            return true
        }
        guard marksMayFollow, theirs.looksLike(drawing, ignoringMarks: true) else { return false }
        if rendering == nil { render(drawing) }
        show(contents, of: theirs)
        return true
    }

    private func cancelRendering() {
        rendering?.cancel()
        rendering = nil
        renderCount += 1
    }

    /// Draws the page off the main actor and shows it if nothing changed meanwhile.
    private func render(_ drawing: Drawing) {
        cancelRendering()
        let count = renderCount
        let page = drawing.page
        let (text, range, spec, highlights) = (page.text, page.frame.page, page.spec, drawing.highlights)
        let (backdrop, pictures, scale, wideColor) = (drawing.backdrop, drawing.pictures, drawing.scale, drawing.wideColor)
        rendering = Task { [weak self] in
            let image = await Self.rendered(
                text, page: range, spec: spec, highlights: highlights, pictures: pictures, backdrop: backdrop, scale: scale,
                wideColor: wideColor)
            guard let self, count == renderCount else { return }
            rendering = nil
            if let image { show(image, of: drawing) }
        }
    }

    /// The page's bitmap from lines of its own: a `PageFrame` is used on one thread. Nothing
    /// for a drawing canceled before it drew.
    @concurrent
    private nonisolated static func rendered(
        _ text: ChapterText, page: Page, spec: PageSpec, highlights: [PageHighlight], pictures: [String: CGImage],
        backdrop: PageBackdrop?, scale: CGFloat, wideColor: Bool
    ) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let frame = PageFrame(text: text, page: page, spec: spec)
        guard !Task.isCancelled else { return nil }
        return frame.image(
            scale: scale, wideColor: wideColor, backdrop: backdrop, highlights: highlights, pictures: pictures)
    }

    private func drawNow(_ drawing: Drawing) {
        let start = CACurrentMediaTime()
        let image = drawing.page.frame.image(
            scale: drawing.scale, wideColor: drawing.wideColor, backdrop: drawing.backdrop, highlights: drawing.highlights,
            pictures: drawing.pictures)
        guard let image else { return }
        show(image, of: drawing)
        let milliseconds = (CACurrentMediaTime() - start) * 1000
        Self.logger.debug("Page drawn: \(milliseconds, format: .fixed(precision: 2)) ms on the main thread")
    }

    /// `contents`: a page's bitmap.
    private func show(_ contents: Any, of drawing: Drawing) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contentsScale = drawing.scale
        layer.contents = contents
        CATransaction.commit()
        drawn = drawing
    }

    // MARK: - VoiceOver

    override var accessibilityLabel: String? {
        get { page.map { $0.text.accessibilityText($0.frame.visibleRange) } }
        set {}
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        switch direction {
        case .left, .next: turn?(true) ?? false
        case .right, .previous: turn?(false) ?? false
        default: false
        }
    }

    /// 从这里朗读 / 拷贝 / 书签 / 查询 on the sentence of the line VoiceOver read last.
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            guard page != nil else { return nil }
            return SentenceAction.allCases.map { action in
                UIAccessibilityCustomAction(name: action.title, image: UIImage(systemName: action.symbolName)) {
                    [weak self] _ in
                    guard let self, let offset = lastReadOffset else { return false }
                    return perform?(action, offset) ?? false
                }
            }
        }
        set {}
    }

    /// The first character of the line VoiceOver read last, on this page.
    private var lastReadOffset: Int? {
        guard let lines = page?.frame.lines, !lines.isEmpty else { return nil }
        return lines[min(max(lastReadLine, 0), lines.count - 1)].range.lowerBound
    }
}

extension PageCanvasView: UIAccessibilityReadingContent {
    func accessibilityLineNumber(for point: CGPoint) -> Int {
        page?.frame.lines.firstIndex { $0.rect.insetBy(dx: 0, dy: -4).contains(point) } ?? NSNotFound
    }

    func accessibilityContent(forLineNumber lineNumber: Int) -> String? {
        guard let lines = page?.frame.lines, lines.indices.contains(lineNumber) else { return nil }
        lastReadLine = lineNumber
        return page?.text.accessibilityText(lines[lineNumber].range)
    }

    func accessibilityFrame(forLineNumber lineNumber: Int) -> CGRect {
        guard let lines = page?.frame.lines, lines.indices.contains(lineNumber) else { return .zero }
        return UIAccessibility.convertToScreenCoordinates(lines[lineNumber].rect, in: self)
    }

    func accessibilityPageContent() -> String? {
        accessibilityLabel
    }
}
