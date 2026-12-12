import ReaderLayout

/// The page a page of the paged reader is made to show, named before its chapter may be
/// laid out that far (PLAN 4.5: pages flow across chapters, and a chapter's first page
/// shows before the whole chapter is laid out). Pages are told apart by their text, never
/// by their numbers, which grow while the pages before them are laid out.
enum PageTarget: Hashable {
    /// The page that holds this character; a chapter's first page holds offset 0.
    case containing(chapter: Int, offset: Int)
    /// A chapter's last page: known once all its pages are.
    case last(chapter: Int)

    var chapter: Int {
        switch self {
        case .containing(let chapter, _), .last(let chapter): chapter
        }
    }

    /// The page's index in a layout of its chapter; nil while it is not laid out yet.
    func pageIndex(in pagination: Pagination) -> Int? {
        switch self {
        case .containing(_, let offset): pagination.pageIndex(containing: offset)
        case .last: pagination.isComplete ? pagination.pages.count - 1 : nil
        }
    }
}
