/// One page of a chapter: the UTF-16 range of the chapter's display text it shows.
public struct Page: Hashable, Sendable {
    public let range: Range<Int>
    /// The page shows one tall picture, alone and centered (`LayoutString`).
    public let isImagePage: Bool

    public init(range: Range<Int>, isImagePage: Bool = false) {
        self.range = range
        self.isImagePage = isImagePage
    }
}

/// A chapter's pages for one layout, as far as they are known: in text order, each
/// beginning where the one before it ends. `PageLayoutEngine` lays them out from an anchor
/// outwards, so a partial pagination is a run of pages around the anchor; a complete one
/// starts at 0 and ends at `chapterLength`.
///
/// Pages are told apart by their ranges, never by their numbers: a page's index grows while
/// pages before it are still being laid out.
public struct Pagination: Hashable, Sendable {
    public let pages: [Page]
    /// The UTF-16 length of the chapter.
    public let chapterLength: Int

    public init(pages: [Page], chapterLength: Int) {
        self.pages = pages
        self.chapterLength = chapterLength
    }

    /// Every page is known: the first starts the chapter and the last ends it.
    public var isComplete: Bool {
        pages.first?.range.lowerBound == 0 && pages.last?.range.upperBound == chapterLength
    }

    /// The page that shows `utf16Offset` (re-anchoring: the first character of a page under
    /// an old layout is on this page under the new one). An offset outside the chapter is
    /// taken to its nearest end, so a stored position past a shortened text lands on the last
    /// page. Nil while that page is not laid out yet.
    public func pageIndex(containing utf16Offset: Int) -> Int? {
        guard let first = pages.first, let last = pages.last else { return nil }
        let offset = min(max(utf16Offset, 0), chapterLength)
        if offset == chapterLength, last.range.upperBound == chapterLength { return pages.count - 1 }
        guard offset >= first.range.lowerBound, offset < last.range.upperBound else { return nil }
        var low = 0
        var high = pages.count
        // The first page that ends after the offset.
        while low < high {
            let middle = (low + high) / 2
            if pages[middle].range.upperBound <= offset { low = middle + 1 } else { high = middle }
        }
        return low
    }
}
