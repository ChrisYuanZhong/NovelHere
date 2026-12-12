import CoreModel

/// Where the status bar's tap takes the scrolling text (design.md §3, the owner's request:
/// "scroll up to the start of the chapter … not to the beginning of the entire book"). Pure.
///
/// The chapter is the place's, the one the title capsule shows. A long TXT chapter is cut
/// into parts that the scrolling reader reads as one text (`ChapterJoins`), so its start is
/// the heading of the stretch the part belongs to. A stretch without a heading (text before
/// the first heading, or a whole file without headings, one stretch from the book's start)
/// goes to the start of the current part instead: the unit its contents entry, the pages
/// and the chapter buttons use, and never the book's start. EPUB chapters never run on.
enum ScrollChapterStart {
    /// The chapter whose start the tap goes to, from the place's chapter `chapter`.
    /// - Parameters:
    ///   - joins: which chapters run on from the one before.
    ///   - toc: the book's contents as stored; a titled entry marks a heading.
    static func chapter(of chapter: Int, joins: ChapterJoins, toc: [TOCEntry]) -> Int {
        let stretch = joins.stretch(containing: chapter)
        let first = stretch.lowerBound
        guard first != chapter else { return chapter }
        let isHeaded = toc.contains { $0.chapterIndex == first && !$0.title.isEmpty }
        return isHeaded ? first : chapter
    }
}
