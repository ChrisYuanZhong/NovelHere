import BookLibrary
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Observation

/// The progress line under each book ("第3章 时间 · 12%"): the chapter of the book's listening
/// position, else its reading position (`ShelfPositions`, decision 68), by its title, and how
/// far that is into the book's text. Both come from the library's outline, read once per
/// book (off the main actor) and kept for the life of the library tab, one observable
/// outline per book: a row's line follows its own book only, so loading one book's outline
/// (or a re-import's) re-renders one line, not every line on the shelf.
final class ShelfProgress {
    /// One book's chapter titles, and the UTF-16 offset at which each chapter starts in the
    /// whole book with the book's length last; empty until read.
    @Observable
    final class Outline {
        fileprivate(set) var titles: [String] = []
        fileprivate(set) var starts: [Int] = []
        /// The untitled chapters' numbers ("Part N", as the contents number them).
        fileprivate(set) var untitled: UntitledParts?
        /// The import the outline was read for: a re-import (same id, other chapters) is
        /// read again.
        @ObservationIgnored fileprivate var importedAt: Date?
    }

    private var outlines: [String: Outline] = [:]

    /// The book's outline, empty until `load` has read it.
    func outline(for bookID: String) -> Outline {
        if let outline = outlines[bookID] { return outline }
        let outline = Outline()
        outlines[bookID] = outline
        return outline
    }

    /// Reads the book's chapters unless they are known for this import of it. A book whose
    /// outline cannot be read shows the chapter's number only.
    func load(_ book: BookRecord, from library: BookLibrary) async {
        if outline(for: book.id).importedAt == book.importedAt { return }
        guard let read = try? await library.outline(bookID: book.id) else { return }
        store(read.chapters.map { ($0.title, $0.utf16Length) }, toc: read.toc, of: book.id, importedAt: book.importedAt)
    }

    /// Keeps a book's chapters (title and UTF-16 length) and their contents' part numbers as
    /// read for one import of it.
    func store(
        _ chapters: [(title: String, utf16Length: Int)], toc: [TOCEntry] = [], of bookID: String, importedAt: Date
    ) {
        var starts = [0]
        for chapter in chapters { starts.append(starts[starts.count - 1] + chapter.utf16Length) }
        let outline = outline(for: bookID)
        outline.importedAt = importedAt
        outline.titles = chapters.map(\.title)
        outline.untitled = UntitledParts(toc: toc, chapterTitles: outline.titles)
        outline.starts = starts
    }

    /// Forgets the books no longer on the shelf.
    func keep(only bookIDs: Set<String>) {
        outlines = outlines.filter { bookIDs.contains($0.key) }
    }

    /// "第3章 时间 · 12%"; "Part 2 · 3%" for an untitled chapter (`ChapterLabel`); "Chapter 4"
    /// while the outline is unknown; nil when the book has no stored position.
    static func text(of outline: Outline, at position: TextPosition?) -> String? {
        guard let position else { return nil }
        guard position.chapterIndex < outline.titles.count, let total = outline.starts.last, total > 0 else {
            return String(localized: "Chapter \(position.chapterIndex + 1)")
        }
        let chapter = ChapterLabel.name(
            outline.titles[position.chapterIndex], index: position.chapterIndex, parts: outline.untitled)
        let reached = outline.starts[position.chapterIndex] + position.utf16Offset
        let share = min(max(Double(reached) / Double(total), 0), 1)
        return chapter + " · " + share.formatted(.percent.precision(.fractionLength(0)))
    }
}
