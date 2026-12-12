/// Lays chapters out off the main actor and keeps the results (PLAN 4.5 "cache page ranges
/// per (chapter, font, size, spacing, insets, view size)"): `PageLayoutEngine` for the paged
/// reader, `ColumnLayoutEngine` for the scrolling page turns. One per reader.
///
/// A layout is kept per chapter text (by hash) and style runs, layout-relevant appearance,
/// font scale, page size and insets (`ChapterText.LayoutKey`, `PageSpec`): a change of colors
/// reuses it, and anything that moves a character is another key, a restyled chapter's new
/// runs included (decision 70), so nothing is ever invalidated by hand.
/// Only complete layouts are kept, the least recently used dropped beyond `cacheLimit`
/// (Scroll (Infinite) keeps only the chapters near the reading place, never the whole book).
/// One whose consumer went away is canceled and forgotten.
public actor LayoutEngine<Layout: Sendable> {
    /// Lays a chapter out from an anchor (`PaginationJob`, `ColumnLayoutJob`), reporting what
    /// is known so far; nil when its task is canceled first.
    typealias Job = @Sendable (_ text: ChapterText, _ spec: PageSpec, _ anchor: Int, _ report: (Layout) -> Void) -> Layout?

    private struct Key: Hashable {
        let text: ChapterText.LayoutKey
        let spec: PageSpec
    }

    private let cacheLimit: Int
    private let job: Job
    private var cache: [Key: Layout] = [:]
    /// Keys of `cache`, least recently used first.
    private var recency: [Key] = []
    /// Layouts laid out rather than taken from the cache.
    private(set) var layoutsStarted = 0

    init(cacheLimit: Int, job: @escaping Job) {
        self.cacheLimit = max(cacheLimit, 1)
        self.job = job
    }

    /// The chapter's layout for a page spec, the part around `anchor` first: the stream
    /// yields the layout known so far and ends with the complete one. A kept layout is
    /// yielded at once, whatever its anchor was. Ending the iteration early cancels the
    /// layout.
    ///
    /// `afresh`: a kept layout is not used but forgotten, and the text is laid out around
    /// `anchor` (and kept once complete). A pagination's breaks depend on its anchor, so the
    /// paged reader asks this when the text on screen becomes another text that it showed
    /// before (a text replacement turned off and on again, decision 121): the pages kept
    /// from then were cut around the place of then.
    public func layout(
        _ text: ChapterText, in spec: PageSpec, around anchor: Int, afresh: Bool = false
    ) -> AsyncStream<Layout> {
        let key = Key(text: text.layoutKey, spec: spec)
        if afresh {
            cache[key] = nil
            recency.removeAll { $0 == key }
        }
        if let kept = cache[key] {
            touch(key)
            return AsyncStream { continuation in
                continuation.yield(kept)
                continuation.finish()
            }
        }
        layoutsStarted += 1
        let (stream, continuation) = AsyncStream.makeStream(of: Layout.self, bufferingPolicy: .unbounded)
        let job = job
        let work = Task.detached(priority: .userInitiated) { [weak self] in
            let result = job(text, spec, anchor) { continuation.yield($0) }
            if let result { await self?.keep(result, for: key) }
            continuation.finish()
        }
        continuation.onTermination = { _ in work.cancel() }
        return stream
    }

    /// The kept layout for this text and page, if it is complete and kept.
    func cachedLayout(of text: ChapterText, in spec: PageSpec) -> Layout? {
        let key = Key(text: text.layoutKey, spec: spec)
        guard let kept = cache[key] else { return nil }
        touch(key)
        return kept
    }

    /// Forgets every kept layout (a memory warning); layouts under way go on.
    public func releaseMemory() {
        cache = [:]
        recency = []
    }

    private func keep(_ layout: Layout, for key: Key) {
        cache[key] = layout
        touch(key)
        while recency.count > cacheLimit {
            cache[recency.removeFirst()] = nil
        }
    }

    private func touch(_ key: Key) {
        recency.removeAll { $0 == key }
        recency.append(key)
    }
}

/// The paged reader's engine: a chapter's pages, the page that holds the anchor first (that
/// page alone, then with its neighbors, then more every few dozen pages).
///
/// Re-anchoring after a change of size, font or page: ask for the new layout with the same
/// anchor (the first character of the page the reader was on, kept across changes) and show
/// `pageIndex(containing: anchor)`. A new layout starts its anchor's page at the line that
/// holds it.
public typealias PageLayoutEngine = LayoutEngine<Pagination>

/// The scrolling page turns' engine (PLAN 4.5 Scroll and Scroll (Infinite)): a chapter's
/// column, the paragraphs around the anchor first, then more both ways. A kept column's
/// y = 0 is the anchor's paragraph it was laid out around.
public typealias ColumnLayoutEngine = LayoutEngine<ChapterColumn>

extension LayoutEngine where Layout == Pagination {
    public static var defaultCacheLimit: Int { 32 }

    public init(cacheLimit: Int = defaultCacheLimit) {
        self.init(cacheLimit: cacheLimit) { PaginationJob(text: $0, spec: $1).run(anchor: $2, report: $3) }
    }
}

extension LayoutEngine where Layout == ChapterColumn {
    public static var defaultCacheLimit: Int { 8 }

    public init(cacheLimit: Int = defaultCacheLimit) {
        self.init(cacheLimit: cacheLimit) { ColumnLayoutJob(text: $0, spec: $1).run(anchor: $2, report: $3) }
    }
}
