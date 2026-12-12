import ReaderLayout

/// One chapter set for the pages (`ReaderChapter`) and its pages for the reader's current
/// layout, as far as they are known: the layout engine reports the page around the anchor
/// first, then its neighbors, then more every few dozen pages, then all of them
/// (`PageLayoutEngine.paginate`). Each report replaces `pagination` and is passed on.
final class ChapterPages {
    let chapter: ReaderChapter
    private(set) var pagination: Pagination?
    private var layout: Task<Void, Never>?

    var index: Int { chapter.index }

    init(_ chapter: ReaderChapter) {
        self.chapter = chapter
    }

    isolated deinit {
        layout?.cancel()
    }

    /// Lays the chapter out in `spec` around `anchor`; `changed` gets each report. `afresh`:
    /// pages the engine kept for this text are not used, and the chapter is cut around
    /// `anchor` (`LayoutEngine.layout`).
    func paginate(
        with engine: PageLayoutEngine, in spec: PageSpec, around anchor: Int, afresh: Bool = false,
        changed: @escaping (ChapterPages) -> Void
    ) {
        layout?.cancel()
        let text = chapter.text
        layout = Task { [weak self] in
            for await pagination in await engine.layout(text, in: spec, around: anchor, afresh: afresh) {
                guard let self, !Task.isCancelled else { return }
                self.pagination = pagination
                changed(self)
            }
        }
    }

    /// Stops the layout (the reader laid out anew, or went far from this chapter).
    func cancel() {
        layout?.cancel()
    }
}
