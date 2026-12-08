import CoreModel
import UIKit

/// What VoiceOver's reading element asks of the scrolling reader.
@MainActor
protocol ScrollReadingSource: AnyObject {
    /// The lines wholly inside the band now, top to bottom.
    func readingLines() -> [ScrollReadingElement.Line]
    /// The band, in screen coordinates.
    var readingFrame: CGRect { get }
    /// Scrolls a band's worth on (`forward`) or back; false at the book's ends.
    func readingScroll(forward: Bool) -> Bool
    /// A sentence menu action on the sentence at `position`; whether it was done.
    func readingPerform(_ action: SentenceAction, at position: TextPosition) -> Bool
}

/// The scrolling reader's text for VoiceOver (PLAN 10 accessibility): one element over the
/// band that reads its lines (`UIAccessibilityReadingContent`, line by line or the whole
/// band), as a page's canvas does, and scrolls a band's worth on a three-finger swipe or
/// when VoiceOver finishes reading it (`accessibilityScroll`). The sentence menu's actions
/// are its custom actions, on the sentence of the line read last (the band's first until it
/// has read one).
final class ScrollReadingElement: UIAccessibilityElement {
    /// A line of the band: where it starts, its characters as spoken (a picture's
    /// placeholder left out), and its rect in the scroll view's coordinates.
    struct Line {
        let position: TextPosition
        let text: String
        let frame: CGRect
    }

    weak var source: (any ScrollReadingSource)?
    /// The line VoiceOver last asked for (`accessibilityContent(forLineNumber:)`).
    private var lastRead: TextPosition?
    /// The band's lines as last read from the source, until the text moves
    /// (`linesMoved`): VoiceOver asks for them once per line it reads, and each read takes
    /// a substring of every line in the band.
    private var readLines: [Line]?

    override init() {
        // The scroll view sets itself as the container once made.
        super.init(accessibilityContainer: NSNull())
        accessibilityTraits = [.staticText, .causesPageTurn]
    }

    private var lines: [Line] {
        if let readLines { return readLines }
        let lines = source?.readingLines() ?? []
        readLines = lines
        return lines
    }

    override var accessibilityFrame: CGRect {
        get { source?.readingFrame ?? .zero }
        set {}
    }

    override var accessibilityLabel: String? {
        get {
            let text = lines.map(\.text).joined()
            return text.isEmpty ? nil : text
        }
        set {}
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        switch direction {
        case .down, .next: source?.readingScroll(forward: true) ?? false
        case .up, .previous: source?.readingScroll(forward: false) ?? false
        default: false
        }
    }

    /// 从这里朗读 / 拷贝 / 书签 / 查询 on the sentence of the line VoiceOver read last.
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            guard !lines.isEmpty else { return nil }
            return SentenceAction.allCases.map { action in
                UIAccessibilityCustomAction(name: action.title, image: UIImage(systemName: action.symbolName)) {
                    [weak self] _ in
                    guard let self, let position = actionPosition else { return false }
                    return source?.readingPerform(action, at: position) ?? false
                }
            }
        }
        set {}
    }

    /// Where an action acts when it is chosen: the line read last while it is still one of
    /// the band's (the text may have moved by read-along, a jump or a finger since), else
    /// the band's first.
    private var actionPosition: TextPosition? {
        let lines = lines
        if let lastRead, lines.contains(where: { $0.position == lastRead }) { return lastRead }
        return lines.first?.position
    }

    /// A VoiceOver scroll moved the text: the line read last is no longer on screen.
    func textMoved() {
        lastRead = nil
        readLines = nil
    }

    /// The text moved or the strip changed: the band's lines are read again when asked for.
    func linesMoved() {
        readLines = nil
    }
}

extension ScrollReadingElement: UIAccessibilityReadingContent {
    func accessibilityLineNumber(for point: CGPoint) -> Int {
        lines.firstIndex { $0.frame.insetBy(dx: 0, dy: -4).contains(point) } ?? NSNotFound
    }

    func accessibilityContent(forLineNumber lineNumber: Int) -> String? {
        let lines = lines
        guard lines.indices.contains(lineNumber) else { return nil }
        lastRead = lines[lineNumber].position
        return lines[lineNumber].text
    }

    func accessibilityFrame(forLineNumber lineNumber: Int) -> CGRect {
        let lines = lines
        guard lines.indices.contains(lineNumber), let view = accessibilityContainer as? UIView else { return .zero }
        return UIAccessibility.convertToScreenCoordinates(lines[lineNumber].frame, in: view)
    }

    func accessibilityPageContent() -> String? {
        accessibilityLabel
    }
}
