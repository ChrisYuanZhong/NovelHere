import OSLog
import ReaderLayout
import UIKit

/// One chapter set for the scrolling reader (`ReaderChapter`) and its column for one layout,
/// as far as it is known (`ChapterColumn`): the layout engine reports the paragraphs around
/// the anchor first, then more both ways, then the whole chapter
/// (`ColumnLayoutEngine.column`). Each report replaces `column` and is passed on. The
/// scrolling counterpart of `ChapterPages`.
final class ScrollChapter {
    /// Replaced by the same chapter in other colors (`recolor`); its column stays.
    private(set) var chapter: ReaderChapter
    private(set) var column: ChapterColumn?
    /// The reader's layout it was laid out for (`ScrollReaderController.layoutCount`).
    let layout: Int
    /// The page it is laid out for: its slices take this spec, so pictures have the
    /// column's sizes.
    private(set) var spec: PageSpec?
    private var task: Task<Void, Never>?

    var index: Int { chapter.index }

    init(_ chapter: ReaderChapter, layout: Int) {
        self.chapter = chapter
        self.layout = layout
    }

    isolated deinit {
        task?.cancel()
    }

    /// Lays the chapter out in `spec` around `anchor` (taken into the chapter); `changed`
    /// gets each report. The first and the last report's time is logged for integration.
    func layOut(
        with engine: ColumnLayoutEngine, in spec: PageSpec, around anchor: Int, changed: @escaping (ScrollChapter) -> Void
    ) {
        task?.cancel()
        self.spec = spec
        let text = chapter.text
        let index = index
        let anchor = min(max(anchor, 0), max(text.length - 1, 0))
        task = Task { [weak self] in
            let start = ContinuousClock.now
            var reports = 0
            for await column in await engine.layout(text, in: spec, around: anchor) {
                guard let self, !Task.isCancelled else { return }
                reports += 1
                if reports == 1 || column.isComplete {
                    let milliseconds = (ContinuousClock.now - start) / .milliseconds(1)
                    let kind = reports == 1 ? "first" : "complete"
                    ScrollReaderController.logger.info(
                        "Column report: chapter \(index), \(kind, privacy: .public), \(column.lines.count) lines, \(milliseconds, format: .fixed(precision: 1)) ms"
                    )
                }
                self.column = column
                changed(self)
            }
        }
    }

    /// The same chapter in new colors (the layout key is the same, so the column holds). Only
    /// the same text: a chapter read after the book's text changed (decision 121) has other
    /// lines than this column, and comes with the new layout the reader then asks for.
    func recolor(_ chapter: ReaderChapter) {
        guard chapter.index == index, chapter.text.text == self.chapter.text.text else { return }
        self.chapter = chapter
    }

    /// The same chapter read again after the book's text changed (decision 121), when it is
    /// set exactly as this one (`ReaderChapter.isSetLike`: no text replacement changed it):
    /// the column and the text drawn stay, so nothing on screen moves or is drawn again, and
    /// the chapter is one of the book's text as it is now, with that text's map. False, and
    /// nothing changes, for a chapter whose text is another: the reader lays out anew.
    func renew(with current: ReaderChapter) -> Bool {
        guard chapter.isSetLike(current) else { return false }
        chapter = chapter.renewed(by: current)
        return true
    }

    /// Stops the layout (a new layout, or the chapter went from the window).
    func cancel() {
        task?.cancel()
    }
}
