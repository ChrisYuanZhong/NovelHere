import ReaderLayout
import UIKit

// A long-press on a page (PLAN 4.5 selection): it selects the sentence under the finger (a
// second one on it, its paragraph) and offers 从这里朗读 / 拷贝 / 书签 / 查询 in the system's
// edit menu (`SentenceMenu`, kept by `SentenceMenuState`). The menu goes when the page turns or
// the reader jumps (`closeMenu`), and its actions act only while their page is the one
// shown, on the selection and the chapter text they were offered for.
extension PageViewController {
    /// The texts a page shows never change; a closed selection is always over this one.
    private static let pageText = 0

    func makeSentenceMenu() -> SentenceMenuState {
        SentenceMenuState(
            text: { Self.pageText },
            changed: { [weak self] _, selection in self?.canvas.marks.selection = selection?.range },
            menu: { [weak self] selection in
                guard let chapter = self?.shown?.chapter.chapter else { return nil }
                return SentenceMenu.menu(for: selection, in: chapter) { [weak self] action in
                    guard let self, let host, host.current === self else { return }
                    host.reader.perform(action, on: selection, in: chapter)
                }
            },
            // Beside the selection's lines on this page, not over them.
            targetRect: { [weak self] selection in
                guard let rects = self?.shown?.frame.highlightRects(for: selection.range), let first = rects.first else {
                    return .null
                }
                return rects.dropFirst().reduce(first) { $0.union($1) }
            },
            began: { [weak self] in self?.host?.reader.surfaceBeganSelecting() },
            ended: { [weak self] in self?.host?.reader.surfaceEndedSelecting() })
    }

    /// Selects as the press is recognized; the menu comes up once the finger lifts.
    @objc func longPressed(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            guard let shown else { return }
            let point = recognizer.location(in: canvas)
            guard let offset = shown.frame.offset(at: point),
                let selected = ReaderSelection.pressed(at: offset, in: shown.chapter.chapter, previous: sentenceMenu.widened)
            else { return }
            sentenceMenu.pressBegan(selecting: selected, at: point)
        case .ended:
            sentenceMenu.pressEnded()
        case .cancelled, .failed:
            sentenceMenu.pressCancelled()
        default:
            break
        }
    }

    /// The menu is up over this page.
    var isMenuUp: Bool { sentenceMenu.isMenuUp }

    /// A tap on the page while a menu is up closes it (`SentenceMenuState.consumesTap`).
    func consumesTap() -> Bool {
        sentenceMenu.consumesTap()
    }

    /// Closes the menu for the reader's own move (a turn, a jump).
    func closeMenu() {
        sentenceMenu.close()
    }
}
