import ReaderLayout
import UIKit

// Taps and long-presses on the scrolling text (PLAN 4.5 selection, 10 Reader): a tap
// anywhere shows or hides the controls (no edge zones; a tap that stops a fling does
// nothing); a long-press selects the sentence under the finger (a second one on it, its
// paragraph) and offers 从这里朗读 / 拷贝 / 书签 / 查询 in the system's edit menu
// (`SentenceMenu`). The menu sits on the root view, which the strip's shifts never move; it
// goes when the text is dragged or the reader jumps (`closeMenu`), and its actions act
// only for the layout they were offered in.
extension ScrollReaderController: UIGestureRecognizerDelegate {
    func installGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        scrollView.addGestureRecognizer(tap)
        scrollView.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(longPressed)))
        view.addInteraction(sentenceMenu)
    }

    /// The touch that stops a fling only stops it.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !scrollView.isDecelerating
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        if consumesTap() { return }
        reader.surfaceTapped()
    }

    /// Selects as the press is recognized; the menu comes up once the finger lifts, after
    /// the system has closed a menu that was up (to it the press is a touch outside it).
    @objc private func longPressed(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            let point = recognizer.location(in: scrollView)
            guard let (key, sliceView) = scrollView.live.first(where: { $0.value.frame.contains(point) }),
                let slice = sliceView.slice, let chapter = blocks[key.chapter]?.chapter,
                let offset = slice.offset(at: scrollView.convert(point, to: sliceView))
            else { return }
            let previous = selection ?? closedSelection?.selection(over: layoutCount)
            guard let selected = ReaderSelection.pressed(at: offset, in: chapter, previous: previous) else { return }
            closedSelection = nil
            reader.surfaceBeganSelecting()
            setSelection(selected)
            pressPoint = recognizer.location(in: view)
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

    /// A tap while a menu is up closes it; the tap that the system used to close one
    /// closes nothing more. True when the tap was the menu's.
    private func consumesTap() -> Bool {
        if selection != nil {
            setSelection(nil)
            sentenceMenu.dismissMenu()
            closedSelection = nil
            return true
        }
        guard closedSelection?.closedByTap(over: layoutCount) == true else { return false }
        closedSelection = nil
        return true
    }

    /// Closes the menu for the reader's own move (a drag, a jump, a new layout): not
    /// reported as the end of a selection, so the move decides whether the text follows the
    /// voice.
    func closeMenu() {
        isMenuUp = false
        pressPoint = nil
        setSelection(nil)
        sentenceMenu.dismissMenu()
        closedSelection = nil
    }

    private func setSelection(_ selection: ReaderSelection?) {
        let old = self.selection
        self.selection = selection
        selectionLayout = layoutCount
        guard old != selection else { return }
        redraw([old, selection].compactMap { $0.map { ($0.chapterIndex, $0.range) } })
    }
}

extension ScrollReaderController: UIEditMenuInteractionDelegate {
    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        guard let selection, let chapter = blocks[selection.chapterIndex]?.chapter else { return nil }
        let layout = selectionLayout
        return SentenceMenu.menu { [weak self] action in
            guard let self, layoutCount == layout else { return }
            reader.perform(action, on: selection, in: chapter)
        }
    }

    /// The menu sits beside the selection's lines on screen, not over them.
    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration)
        -> CGRect
    {
        guard let selection else { return .null }
        var union = CGRect.null
        for (key, sliceView) in scrollView.live where key.chapter == selection.chapterIndex {
            for rect in sliceView.slice?.highlightRects(for: selection.range) ?? [] {
                union = union.union(sliceView.convert(rect, to: view))
            }
        }
        return union.intersection(view.bounds)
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
        if let selection { closedSelection = ClosedSelection(selection: selection, text: layoutCount, closedAt: .now) }
        setSelection(nil)
        let wasUp = isMenuUp
        isMenuUp = false
        if wasUp { reader.surfaceEndedSelecting() }
    }
}
