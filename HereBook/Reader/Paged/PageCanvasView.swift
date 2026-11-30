import OSLog
import ReaderLayout
import UIKit

/// What is marked on a page, by UTF-16 range in its chapter.
struct PageMarks: Equatable {
    /// The sentence read aloud.
    var listening: Range<Int>?
    /// A search hit, for a moment after a jump to it.
    var mark: Range<Int>?
    /// A long-pressed sentence or paragraph while its menu is up.
    var selection: Range<Int>?
}

/// A page's surface: the theme's page, opaque, and the page's text drawn with ReaderLayout
/// (`PageFrame.draw`) over its marks, with its pictures once decoded; the theme's colour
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

    var marks = PageMarks() {
        didSet { if marks != oldValue { setNeedsDisplay() } }
    }

    /// The theme's colours for the marks (`ReaderMarkColors`).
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

    /// The theme's picture, drawn filling the page.
    var picture: CGImage? {
        didSet { if picture !== oldValue { setNeedsDisplay() } }
    }

    /// The theme's colour, shown alone while the page is not laid out.
    var pageColor: UIColor = .systemBackground {
        didSet {
            backgroundColor = pageColor
            setNeedsDisplay()
        }
    }

    /// A three-finger swipe or the end of VoiceOver's reading: true for the next page.
    /// Answers whether the page turned.
    var turn: ((_ forward: Bool) -> Bool)?

    private static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "Reader")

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
        page.frame.draw(in: context, backgroundImage: picture, highlights: highlights(), pictures: pictures)
        let milliseconds = (CACurrentMediaTime() - start) * 1000
        Self.logger.debug("Page drawn: \(milliseconds, format: .fixed(precision: 2)) ms on the main thread")
    }

    /// The marks in the theme's colours: the listening sentence under a search hit, both
    /// under a selection; the listening sentence underlined too where colour alone is not
    /// enough.
    private func highlights() -> [PageHighlight] {
        guard let colors = markColors else { return [] }
        var highlights: [PageHighlight] = []
        if let range = marks.listening {
            let underline = ReaderMarkColors.underlinesListening(in: traitCollection) ? colors.underline.cgColor : nil
            highlights.append(PageHighlight(range: range, color: colors.listening.cgColor, underline: underline))
        }
        if let range = marks.mark { highlights.append(PageHighlight(range: range, color: colors.search.cgColor)) }
        if let range = marks.selection { highlights.append(PageHighlight(range: range, color: colors.selection.cgColor)) }
        return highlights
    }

    /// The characters of a range, as read aloud by VoiceOver: a picture's placeholder left
    /// out.
    private func spoken(_ range: Range<Int>) -> String? {
        guard let page else { return nil }
        let units = page.text.string.string as NSString
        let lower = min(max(range.lowerBound, 0), units.length)
        let upper = min(max(range.upperBound, lower), units.length)
        return units.substring(with: NSRange(lower..<upper)).replacingOccurrences(of: "\u{FFFC}", with: "")
    }

    // MARK: - VoiceOver

    override var accessibilityLabel: String? {
        get { page.flatMap { spoken($0.frame.visibleRange) } }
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
        return spoken(lines[lineNumber].range)
    }

    func accessibilityFrame(forLineNumber lineNumber: Int) -> CGRect {
        guard let lines = page?.frame.lines, lines.indices.contains(lineNumber) else { return .zero }
        return UIAccessibility.convertToScreenCoordinates(lines[lineNumber].rect, in: self)
    }

    func accessibilityPageContent() -> String? {
        accessibilityLabel
    }
}
