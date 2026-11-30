import ReaderLayout
import UIKit

// A long-press on a page (PLAN 4.5 selection): it selects the sentence under the finger (a
// second one on it, its paragraph) and offers 从这里朗读 / 拷贝 / 书签 / 查询 in the system's
// edit menu (`SentenceMenu`). The menu goes when the page turns or the reader jumps
// (`closeMenu`), and its actions act only while their page is the one shown, on the
// selection and the chapter text they were offered for.
extension PageViewController: UIEditMenuInteractionDelegate {
    /// The texts a page shows never change; a closed selection is always over this one.
    private static let pageText = 0

    /// Selects as the press is recognised; the menu comes up once the finger lifts, after
    /// the system has closed a menu that was up (to it the press is a touch outside it).
    @objc func longPressed(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            guard let shown, let host else { return }
            let point = recognizer.location(in: canvas)
            let previous = selection ?? closedSelection?.selection(over: Self.pageText)
            guard let offset = shown.frame.offset(at: point),
                let selected = ReaderSelection.pressed(at: offset, in: shown.chapter.chapter, previous: previous)
            else { return }
            closedSelection = nil
            host.reader.surfaceBeganSelecting()
            setSelection(selected)
            pressPoint = point
        case .ended:
            DispatchQueue.main.async { [weak self] in self?.presentMenu() }
        case .cancelled, .failed:
            pressPoint = nil
        default:
            break
        }
    }

    /// The menu for the selection a press just made.
    private func presentMenu() {
        guard let point = pressPoint else { return }
        pressPoint = nil
        guard selection != nil else { return }
        isMenuUp = true
        menuCount += 1
        sentenceMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: menuCount as NSNumber, sourcePoint: point))
    }

    /// A tap on the page while a menu is up closes it; the tap that the system used to
    /// close one closes nothing more. True when the tap was the menu's.
    func consumesTap() -> Bool {
        if selection != nil {
            setSelection(nil)
            sentenceMenu.dismissMenu()
            closedSelection = nil
            return true
        }
        guard closedSelection?.closedByTap(over: Self.pageText) == true else { return false }
        closedSelection = nil
        return true
    }

    /// Closes the menu for the reader's own move (a turn, a jump): not reported as the end
    /// of a selection, so the move decides whether the text follows the voice.
    func closeMenu() {
        isMenuUp = false
        pressPoint = nil
        setSelection(nil)
        sentenceMenu.dismissMenu()
        closedSelection = nil
    }

    private func setSelection(_ selection: ReaderSelection?) {
        self.selection = selection
        canvas.marks.selection = selection?.range
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        guard let selection, let chapter = shown?.chapter.chapter else { return nil }
        return SentenceMenu.menu { [weak self] action in
            guard let self, let host, host.current === self else { return }
            host.reader.perform(action, on: selection, in: chapter)
        }
    }

    /// The menu sits beside the selection's lines on this page, not over them.
    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration)
        -> CGRect
    {
        guard let selection, let rects = shown?.frame.highlightRects(for: selection.range), let first = rects.first else {
            return .null
        }
        return rects.dropFirst().reduce(first) { $0.union($1) }
    }

    /// The text may follow the sentence read aloud again, unless the reader closed the menu
    /// itself. Only the latest menu's going clears the selection.
    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration,
        animator: any UIEditMenuInteractionAnimating
    ) {
        guard (configuration.identifier as? NSNumber)?.intValue == menuCount else { return }
        // A press is making a new selection: it keeps it, and its own menu follows.
        guard pressPoint == nil else {
            isMenuUp = false
            return
        }
        if let selection { closedSelection = ClosedSelection(selection: selection, text: Self.pageText, closedAt: .now) }
        setSelection(nil)
        let wasUp = isMenuUp
        isMenuUp = false
        if wasUp { host?.reader.surfaceEndedSelecting() }
    }
}
