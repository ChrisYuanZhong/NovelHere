import ReaderLayout
import UIKit

// Taps and long-presses on the scrolling text (PLAN 4.5 selection, 10 Reader): a tap
// anywhere shows or hides the controls (no edge zones; a tap that stops a fling does
// nothing); a long-press selects the sentence under the finger (a second one on it, its
// paragraph) and offers 从这里朗读 / 拷贝 / 书签 / 查询 in the system's edit menu
// (`SentenceMenu`, kept by `SentenceMenuState`). The menu sits on the root view, which the
// strip's shifts never move; it goes when the text is dragged or the reader jumps
// (`closeMenu`), and its actions act only for the layout they were offered in.
extension ScrollReaderController: UIGestureRecognizerDelegate {
    func installGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        scrollView.addGestureRecognizer(tap)
        scrollView.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(longPressed)))
        view.addInteraction(sentenceMenu.interaction)
    }

    func makeSentenceMenu() -> SentenceMenuState {
        SentenceMenuState(
            text: { [weak self] in self?.layoutCount ?? 0 },
            changed: { [weak self] old, new in
                self?.redraw([old, new].compactMap { $0.map { ($0.chapterIndex, $0.range) } })
            },
            menu: { [weak self] selection in
                guard let self, let chapter = blocks[selection.chapterIndex]?.chapter else { return nil }
                let layout = layoutCount
                return SentenceMenu.menu(for: selection, in: chapter) { [weak self] action in
                    guard let self, layoutCount == layout else { return }
                    reader.perform(action, on: selection, in: chapter)
                }
            },
            // Beside the selection's lines on screen, not over them.
            targetRect: { [weak self] selection in
                guard let self else { return .null }
                var union = CGRect.null
                for (key, sliceView) in scrollView.live where key.chapter == selection.chapterIndex {
                    for rect in sliceView.slice?.highlightRects(for: selection.range) ?? [] {
                        union = union.union(sliceView.convert(rect, to: view))
                    }
                }
                return union.intersection(view.bounds)
            },
            began: { [weak self] in self?.reader.surfaceBeganSelecting() },
            ended: { [weak self] in self?.reader.surfaceEndedSelecting() })
    }

    /// The touch that stops a fling only stops it.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !scrollView.isDecelerating
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        if sentenceMenu.consumesTap() { return }
        reader.surfaceTapped()
    }

    /// Selects as the press is recognized; the menu comes up once the finger lifts.
    @objc private func longPressed(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            let point = recognizer.location(in: scrollView)
            guard let (key, sliceView) = scrollView.live.first(where: { $0.value.frame.contains(point) }),
                let slice = sliceView.slice, let chapter = blocks[key.chapter]?.chapter,
                let offset = slice.offset(at: scrollView.convert(point, to: sliceView)),
                let selected = ReaderSelection.pressed(at: offset, in: chapter, previous: sentenceMenu.widened)
            else { return }
            sentenceMenu.pressBegan(selecting: selected, at: recognizer.location(in: view))
        case .ended:
            sentenceMenu.pressEnded()
        case .cancelled, .failed:
            sentenceMenu.pressCancelled()
        default:
            break
        }
    }

    /// The menu is up over the text.
    var isMenuUp: Bool { sentenceMenu.isMenuUp }

    /// Closes the menu for the reader's own move (a drag, a jump, a new layout).
    func closeMenu() {
        sentenceMenu.close()
    }
}
