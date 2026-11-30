/// Lays chapters out as tall columns off the main actor and keeps the results, for the
/// scrolling page turns (PLAN 4.5 Scroll and Scroll (Infinite)): one per scrolling reader.
///
/// It works as `PageLayoutEngine` does. A column is kept per chapter text (by hash),
/// layout-relevant appearance, font scale and page spec (`ChapterText.LayoutKey`,
/// `PageSpec`), so a change of colors reuses it and anything that moves a character is
/// another key; nothing is invalidated by hand. Only complete columns are kept, the least
/// recently used dropped beyond `cacheLimit`: Scroll (Infinite) keeps only the chapters near
/// the reading place, never the whole book. One whose consumer went away is canceled and
/// forgotten.
public actor ColumnLayoutEngine {
    public static let defaultCacheLimit = 8

    private struct Key: Hashable {
        let text: ChapterText.LayoutKey
        let spec: PageSpec
    }

    private let cacheLimit: Int
    private var cache: [Key: ChapterColumn] = [:]
    /// Keys of `cache`, least recently used first.
    private var recency: [Key] = []
    /// Columns laid out rather than taken from the cache.
    private(set) var columnsStarted = 0

    public init(cacheLimit: Int = defaultCacheLimit) {
        self.cacheLimit = max(cacheLimit, 1)
    }

    /// The chapter's column for a page spec, the lines around `anchor` first: the stream
    /// yields the column known so far (the paragraphs around the anchor, then more both ways)
    /// and ends with the complete column. A kept column is yielded at once, whatever its
    /// anchor was (its y = 0 is that anchor's paragraph). Ending the iteration early cancels
    /// the layout.
    public func column(_ text: ChapterText, in spec: PageSpec, around anchor: Int) -> AsyncStream<ChapterColumn> {
        let key = Key(text: text.layoutKey, spec: spec)
        if let kept = cache[key] {
            touch(key)
            return AsyncStream { continuation in
                continuation.yield(kept)
                continuation.finish()
            }
        }
        columnsStarted += 1
        let (stream, continuation) = AsyncStream.makeStream(of: ChapterColumn.self, bufferingPolicy: .unbounded)
        let work = Task.detached(priority: .userInitiated) { [weak self] in
            let job = ColumnLayoutJob(text: text, spec: spec)
            let result = job.run(anchor: anchor) { continuation.yield($0) }
            if let result { await self?.keep(result, for: key) }
            continuation.finish()
        }
        continuation.onTermination = { _ in work.cancel() }
        return stream
    }

    /// The kept column for this text and page, if it is complete and kept.
    public func cachedColumn(of text: ChapterText, in spec: PageSpec) -> ChapterColumn? {
        let key = Key(text: text.layoutKey, spec: spec)
        guard let kept = cache[key] else { return nil }
        touch(key)
        return kept
    }

    /// Forgets every kept column (a memory warning); layouts under way go on.
    public func releaseMemory() {
        cache = [:]
        recency = []
    }

    private func keep(_ column: ChapterColumn, for key: Key) {
        cache[key] = column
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
