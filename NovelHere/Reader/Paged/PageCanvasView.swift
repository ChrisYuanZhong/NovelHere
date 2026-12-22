import OSLog
import ReaderLayout
import UIKit

/// A page's surface: the theme's page, opaque, and the page's text drawn with ReaderLayout
/// (`PageFrame.draw`) over its marks, with its pictures once decoded; the theme's color
/// alone while the page is not laid out yet. No glass and nothing translucent on it, which
/// keeps page turns smooth.
///
/// For VoiceOver it is one element that reads its page (`UIAccessibilityReadingContent`,
/// line by line or the whole page) and turns the page when VoiceOver finishes reading it
/// or on a three-finger swipe (`accessibilityScroll`). The sentence menu's actions are its
/// custom actions, on the sentence of the line VoiceOver read last (the page's first
/// until it has read one).
final class PageCanvasView: UIView {
    /// The page's lines and the text they are of; nil while the page is not laid out.
    var page: (frame: PageFrame, text: ChapterText)? {
        didSet {
            setNeedsDisplay()
            isAccessibilityElement = page != nil
            lastReadLine = 0
        }
    }

    /// What is marked in the page's chapter; the page is drawn again only when what it
    /// shows of them changes (`PageMarks.clipped(to:)`): each sentence read aloud would
    /// otherwise redraw every live page of its chapter.
    var marks = PageMarks() {
        didSet {
            guard let shown = page?.frame.page.range, marks.clipped(to: shown) != oldValue.clipped(to: shown) else { return }
            setNeedsDisplay()
        }
    }

    /// The theme's colors for the marks (`ReaderMarkColors`).
    var markColors: ReaderMarkColors? {
        didSet { setNeedsDisplay() }
    }

    /// The page's pictures decoded so far, by name (`PagePicture.name`).
    var pictures: [String: CGImage] = [:] {
        didSet { setNeedsDisplay() }
    }

    /// A sentence menu action from VoiceOver on the sentence at an offset; answers whether
    /// it was done.
    var perform: ((_ action: SentenceAction, _ offset: Int) -> Bool)?
    /// The line VoiceOver last asked for (`accessibilityContent(forLineNumber:)`).
    private var lastReadLine = 0

    /// The theme's picture, drawn filling the page. The same picture fitted to the page's size
    /// (`PageBackdrop.fitted`) looks the same: the page is not drawn again for it.
    var backdrop: PageBackdrop? {
        didSet { if backdrop?.picture !== oldValue?.picture { setNeedsDisplay() } }
    }

    /// The theme's color, shown alone while the page is not laid out.
    var pageColor: UIColor = .systemBackground {
        didSet {
            backgroundColor = pageColor
            setNeedsDisplay()
        }
    }

    /// A three-finger swipe or the end of VoiceOver's reading: true for the next page.
    /// Answers whether the page turned.
    var turn: ((_ forward: Bool) -> Bool)?

    private static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Reader")

    init() {
        super.init(frame: .zero)
        isOpaque = true
        contentMode = .redraw
        accessibilityTraits = [.staticText, .causesPageTurn]
        // The sentence read aloud is underlined under these (`ReaderMarkColors`).
        registerForTraitChanges([UITraitAccessibilityContrast.self]) { (canvas: PageCanvasView, _) in
            canvas.setNeedsDisplay()
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(differentiationChanged),
            name: UIAccessibility.differentiateWithoutColorDidChangeNotification, object: nil)
    }

    @objc private func differentiationChanged() {
        setNeedsDisplay()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("PageCanvasView is not decoded from archives")
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        guard let page else {
            context.setFillColor(pageColor.cgColor)
            context.fill(bounds)
            return
        }
        let start = CACurrentMediaTime()
        page.frame.draw(in: context, backdrop: backdrop, highlights: highlights(), pictures: pictures)
        let milliseconds = (CACurrentMediaTime() - start) * 1000
        Self.logger.debug("Page drawn: \(milliseconds, format: .fixed(precision: 2)) ms on the main thread")
    }

    /// The marks in the theme's colors (`PageMarks.highlights`).
    private func highlights() -> [PageHighlight] {
        guard let colors = markColors else { return [] }
        return marks.highlights(colors, underlinesListening: ReaderMarkColors.underlinesListening(in: traitCollection))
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
