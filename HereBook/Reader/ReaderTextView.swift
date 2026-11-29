import OSLog
import UIKit

/// What the chapter's text view tells the reader.
protocol ReaderTextViewDelegate: AnyObject {
    /// A tap that was not dismissing the sentence menu.
    func readerTextViewTapped(_ view: ReaderTextView)
    /// The sentence that holds a character, for a long-press; nil selects nothing.
    func readerTextView(_ view: ReaderTextView, sentenceAt utf16Offset: Int) -> NSRange?
    /// 从这里朗读 on a long-pressed sentence.
    func readerTextView(_ view: ReaderTextView, readFrom utf16Offset: Int)
    /// The user started dragging the text.
    func readerTextViewBeganDragging(_ view: ReaderTextView)
    /// A long-press selected a sentence and its menu comes up: the text holds still.
    func readerTextViewBeganSelecting(_ view: ReaderTextView)
    /// The sentence menu went, over the same text it came up over.
    func readerTextViewEndedSelecting(_ view: ReaderTextView)
    /// The text stopped moving, by the user or not; `topOffset` is the first character at
    /// the top of the reading area.
    func readerTextView(_ view: ReaderTextView, settledAt topOffset: Int)
}

/// One chapter as plain scrolling text (PLAN 4.5, first listening build): a read-only
/// TextKit 2 text view that lays out only what is near the screen, so a chapter of over
/// 100,000 characters opens without laying out the whole of it.
///
/// The view is opaque and fills the screen; its text keeps clear of the status bar and the
/// home indicator by the window's safe area, not the view's, so showing or hiding the
/// reader's bars never moves the text. Offsets are UTF-16 offsets into the chapter's
/// display text, which is the view's text unchanged.
final class ReaderTextView: UITextView {
    enum Placement {
        /// This character at the top of the reading area.
        case top(Int)
        /// These characters in view, a little below the top.
        case revealing(NSRange)
    }

    weak var reader: ReaderTextViewDelegate?

    /// Where to scroll once the view has a size, for text shown before it had one.
    private var pendingPlacement: Placement?
    private var listeningRange: NSRange?
    /// The long-pressed sentence while its menu is up.
    private(set) var selectedSentence: NSRange?
    /// Counts the texts shown: a sentence menu acts only on the text it was opened over.
    private(set) var shownText = 0
    /// `shownText` when the sentence menu opened; nil while none is up, or once the reader
    /// itself closed it.
    var menuText: Int?
    private var placedWidth: CGFloat = 0
    /// The top character when the text last stopped, kept across a change of width.
    private var settledTopOffset = 0
    lazy var sentenceMenu = UIEditMenuInteraction(delegate: self)

    private static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "Reader")
    /// Enough for the estimate to settle; a jump never loops on a layout that keeps moving.
    private static let maximumJumps = 8
    private static let listeningColor = UIColor.systemYellow.withAlphaComponent(0.35)
    private static let selectionColor = UIColor.tintColor.withAlphaComponent(0.25)

    init() {
        super.init(frame: .zero, textContainer: nil)
        isEditable = false
        // The long-press selects a whole sentence for its own menu instead.
        isSelectable = false
        backgroundColor = .systemBackground
        contentInsetAdjustmentBehavior = .never
        alwaysBounceVertical = true
        textContainer.lineFragmentPadding = 0
        delegate = self
        addInteraction(sentenceMenu)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(longPressed)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ReaderTextView is not decoded from archives")
    }

    // MARK: - Showing a chapter

    /// Replaces the text and scrolls to `placement`, at once when the view has its size.
    /// A sentence menu that is up goes: its sentence was of the text before.
    func show(_ text: NSAttributedString, at placement: Placement) {
        let start = CACurrentMediaTime()
        shownText += 1
        closeSentenceMenu()
        listeningRange = nil
        selectedSentence = nil
        attributedText = text
        jump(to: placement)
        let milliseconds = (CACurrentMediaTime() - start) * 1000
        Self.logger.info(
            "Chapter shown: \(text.length) UTF-16 units, \(milliseconds, format: .fixed(precision: 1)) ms on the main thread"
        )
    }

    /// Closes the sentence menu for the reader's own move: not reported as the end of a
    /// selection, so the move decides whether the text follows the voice.
    private func closeSentenceMenu() {
        menuText = nil
        sentenceMenu.dismissMenu()
    }

    /// Scrolls to `placement` (once the view has a size) and reports where the text rests.
    /// A sentence menu that is up goes, as its sentence moves away from under it.
    func jump(to placement: Placement) {
        closeSentenceMenu()
        pendingPlacement = placement
        placeIfSized()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateInsets()
        if bounds.width != placedWidth, pendingPlacement == nil, placedWidth > 0 {
            // Turned or resized: the same text stays at the top.
            pendingPlacement = .top(settledTopOffset)
        }
        placeIfSized()
    }

    private func placeIfSized() {
        guard let placement = pendingPlacement, bounds.width > 0, window != nil else { return }
        pendingPlacement = nil
        updateInsets()
        placedWidth = bounds.width
        layoutIfNeeded()
        switch placement {
        case .top(let offset): scroll(toTop: offset)
        case .revealing(let range): reveal(range, animated: false)
        }
        settled()
    }

    /// Clear of the status bar and home indicator (the window's safe area), with a column
    /// no wider than is comfortable to read on an iPad.
    private func updateInsets() {
        let safe = window?.safeAreaInsets ?? .zero
        let side = max(20, (bounds.width - 680) / 2)
        let insets = UIEdgeInsets(top: safe.top + 12, left: side, bottom: safe.bottom + 48, right: side)
        if textContainerInset != insets { textContainerInset = insets }
        let indicators = UIEdgeInsets(top: safe.top, left: 0, bottom: safe.bottom, right: 0)
        if verticalScrollIndicatorInsets != indicators { verticalScrollIndicatorInsets = indicators }
    }

    // MARK: - Positions on screen

    /// Where the text can be seen: inside the view's own safe area, which also leaves out
    /// the reader's bars while they are shown.
    private var readingArea: CGRect {
        let top = readingTop
        return CGRect(
            x: 0, y: contentOffset.y + top, width: bounds.width, height: bounds.height - top - safeAreaInsets.bottom)
    }

    /// How far below the view's top the first line that can be seen starts.
    private var readingTop: CGFloat {
        max(safeAreaInsets.top, textContainerInset.top)
    }

    /// The first character of the line at the top of the reading area; the chapter's start
    /// while the text is scrolled to its top, where the reader's bars (always shown when the
    /// play button is tapped) cover the chapter's heading but the reader has it in view.
    var topVisibleOffset: Int {
        guard contentOffset.y > -adjustedContentInset.top + 0.5 else { return 0 }
        let point = CGPoint(x: textContainerInset.left, y: contentOffset.y + readingTop + 1)
        guard let position = closestPosition(to: point) else { return 0 }
        return offset(from: beginningOfDocument, to: position)
    }

    /// Whether the characters are on screen: wholly, or at least in part.
    func isShowing(_ range: NSRange, entirely: Bool) -> Bool {
        guard let rect = rect(of: range) else { return false }
        return entirely ? readingArea.contains(rect) : readingArea.intersects(rect)
    }

    /// The area the characters cover, in the view's content.
    func rect(of range: NSRange) -> CGRect? {
        guard range.location >= 0, NSMaxRange(range) <= textStorage.length,
            let start = position(from: beginningOfDocument, offset: range.location),
            let end = position(from: start, offset: range.length),
            let textRange = textRange(from: start, to: end)
        else { return nil }
        let rects = selectionRects(for: textRange).map(\.rect).filter { !$0.isEmpty }
        guard var union = rects.first else { return caretRect(for: start) }
        for rect in rects.dropFirst() { union = union.union(rect) }
        return union
    }

    private func scroll(toTop offset: Int) {
        guard let position = position(from: beginningOfDocument, offset: min(max(offset, 0), textStorage.length)) else {
            return
        }
        jumpPrecisely { caretRect(for: position).minY - readingTop }
    }

    /// Scrolls the characters into view, a fifth of the way down the reading area, unless
    /// they are already wholly in view. Only a short move is animated; a long one is a jump.
    func reveal(_ range: NSRange, animated: Bool) {
        guard let rect = rect(of: range) else { return }
        let area = readingArea
        guard !area.contains(rect) else { return }
        let safeTop = area.minY - contentOffset.y
        let target = { (rect: CGRect) in rect.minY - safeTop - area.height * 0.2 }
        if animated, abs(target(rect) - contentOffset.y) < bounds.height * 2 {
            setContentOffset(CGPoint(x: 0, y: clampedOffset(target(rect))), animated: true)
            return
        }
        jumpPrecisely { self.rect(of: range).map(target) }
        // An animated move reports where it ends; this one does so now.
        if animated { settled() }
    }

    /// Scrolls so that `target` (a content offset worked out from the layout) is the top.
    /// TextKit 2 places text it has not laid out yet by estimate, and each move lays out
    /// the text around where it lands, which corrects the estimate; so the move is repeated
    /// until the target stays put (two to four moves in a chapter of 15,000 characters,
    /// measured). The content size is only trusted after that.
    private func jumpPrecisely(to target: () -> CGFloat?) {
        for _ in 0..<Self.maximumJumps {
            guard let y = target().map({ max($0, 0) }) else { return }
            if abs(y - contentOffset.y) < 0.5 { break }
            contentOffset = CGPoint(x: 0, y: y)
            layoutIfNeeded()
        }
        contentOffset = CGPoint(x: 0, y: clampedOffset(contentOffset.y))
    }

    private func clampedOffset(_ y: CGFloat) -> CGFloat {
        min(max(y, 0), max(contentSize.height - bounds.height, 0))
    }

    fileprivate func settled() {
        settledTopOffset = topVisibleOffset
        reader?.readerTextView(self, settledAt: settledTopOffset)
    }

    // MARK: - Highlights

    /// The sentence being read aloud; nil removes the highlight.
    func setListeningRange(_ range: NSRange?) {
        guard range != listeningRange else { return }
        let old = listeningRange
        listeningRange = range
        repaint(clearing: [old])
    }

    func setSelectedSentence(_ range: NSRange?) {
        let old = selectedSentence
        selectedSentence = range
        repaint(clearing: [old])
    }

    /// Both highlights are background colours of the text; the listening one under the
    /// selection where they meet.
    private func repaint(clearing old: [NSRange?]) {
        let length = textStorage.length
        let valid = { (range: NSRange?) -> NSRange? in
            guard let range, range.location >= 0, NSMaxRange(range) <= length else { return nil }
            return range
        }
        textStorage.beginEditing()
        for range in old.compactMap(valid) {
            textStorage.removeAttribute(.backgroundColor, range: range)
        }
        if let range = valid(listeningRange) {
            textStorage.addAttribute(.backgroundColor, value: Self.listeningColor, range: range)
        }
        if let range = valid(selectedSentence) {
            textStorage.addAttribute(.backgroundColor, value: Self.selectionColor, range: range)
        }
        textStorage.endEditing()
    }
}

extension ReaderTextView: UITextViewDelegate {
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        reader?.readerTextViewBeganDragging(self)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { settled() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        settled()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        settled()
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        settled()
    }
}
