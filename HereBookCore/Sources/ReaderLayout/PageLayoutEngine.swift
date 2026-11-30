/// Lays chapters out in pages off the main actor and keeps the results (PLAN 4.5 "cache
/// page ranges per (chapter, font, size, spacing, insets, view size)"): one per reader.
///
/// A pagination is kept per chapter text (by hash), layout-relevant appearance, font scale,
/// page size and insets (`ChapterText.LayoutKey`, `PageSpec`); any change of them is another
/// key, so nothing is ever invalidated by hand. The least recently used are dropped beyond
/// `cacheLimit`. Only complete paginations are kept: one whose consumer went away is
/// cancelled and forgotten.
public actor PageLayoutEngine {
    public static let defaultCacheLimit = 32

    private struct Key: Hashable {
        let text: ChapterText.LayoutKey
        let spec: PageSpec
    }

    private let cacheLimit: Int
    private var cache: [Key: Pagination] = [:]
    /// Keys of `cache`, least recently used first.
    private var recency: [Key] = []
    /// Paginations laid out rather than taken from the cache.
    private(set) var paginationsStarted = 0

    public init(cacheLimit: Int = defaultCacheLimit) {
        self.cacheLimit = max(cacheLimit, 1)
    }

    /// The chapter's pages for a page spec, the page that holds `anchor` first: the stream
    /// yields the pages known so far (the anchor's page alone, then with its neighbours,
    /// then more every few dozen pages) and ends with the complete pagination. A kept
    /// pagination is yielded at once, whatever its anchor was. Ending the iteration early
    /// cancels the layout.
    ///
    /// Re-anchoring after a change of size, font or page: ask for the new layout with the
    /// same anchor (the first character of the page the reader was on, kept across changes)
    /// and show `pageIndex(containing: anchor)`. A new layout starts its anchor's page at the
    /// line that holds it.
    public func paginate(_ text: ChapterText, in spec: PageSpec, around anchor: Int) -> AsyncStream<Pagination> {
        let key = Key(text: text.layoutKey, spec: spec)
        if let kept = cache[key] {
            touch(key)
            return AsyncStream { continuation in
                continuation.yield(kept)
                continuation.finish()
            }
        }
        paginationsStarted += 1
        let (stream, continuation) = AsyncStream.makeStream(of: Pagination.self, bufferingPolicy: .unbounded)
        let work = Task.detached(priority: .userInitiated) { [weak self] in
            let job = PaginationJob(text: text, spec: spec)
            let result = job.run(anchor: anchor) { continuation.yield($0) }
            if let result { await self?.keep(result, for: key) }
            continuation.finish()
        }
        continuation.onTermination = { _ in work.cancel() }
        return stream
    }

    /// The kept pagination for this text and page, if it is complete and kept.
    public func cachedPagination(of text: ChapterText, in spec: PageSpec) -> Pagination? {
        let key = Key(text: text.layoutKey, spec: spec)
        guard let kept = cache[key] else { return nil }
        touch(key)
        return kept
    }

    private func keep(_ pagination: Pagination, for key: Key) {
        cache[key] = pagination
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
