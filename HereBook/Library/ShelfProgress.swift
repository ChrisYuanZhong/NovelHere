import BookLibrary
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Observation
import Storage

/// The progress line under each book ("第3章 时间 · 12%"): the chapter of the newer of the
/// book's stored reading and listening positions, by its title, and how far that is into
/// the book's text. Both come from the library's outline, read once per book (off the main
/// actor) and kept for the life of the library tab.
@Observable
final class ShelfProgress {
    /// Per book: each chapter's title, and the UTF-16 offset at which each chapter starts in
    /// the whole book with the book's length last. Kept with the record it was read for, so
    /// a re-imported book (same id, other chapters) is read again.
    private var outlines: [String: (book: BookRecord, titles: [String], starts: [Int])] = [:]

    /// Reads the book's chapters unless they are known for this version of it. A book whose
    /// outline cannot be read shows the chapter's number only.
    func load(_ book: BookRecord, from library: BookLibrary) async {
        if outlines[book.id]?.book == book { return }
        guard let outline = try? await library.outline(bookID: book.id) else { return }
        var starts = [0]
        for chapter in outline.chapters { starts.append(starts[starts.count - 1] + chapter.utf16Length) }
        outlines[book.id] = (book, outline.chapters.map(\.title), starts)
    }

    /// "第3章 时间 · 12%"; "Chapter 4" while the outline is unknown (or the chapter has no
    /// title); nil when the book has no stored position.
    func text(for book: BookRecord, positions: BookPositions?) -> String? {
        guard let position = Self.latest(positions) else { return nil }
        guard let outline = outlines[book.id], position.chapterIndex < outline.titles.count,
            let total = outline.starts.last, total > 0
        else {
            return String(localized: "Chapter \(position.chapterIndex + 1)")
        }
        let title = outline.titles[position.chapterIndex].trimmingCharacters(in: .whitespacesAndNewlines)
        let chapter = title.isEmpty ? String(localized: "Chapter \(position.chapterIndex + 1)") : title
        let reached = outline.starts[position.chapterIndex] + position.utf16Offset
        let share = min(max(Double(reached) / Double(total), 0), 1)
        return chapter + " · " + share.formatted(.percent.precision(.fractionLength(0)))
    }

    /// The position the user moved last, reading or listening.
    private static func latest(_ positions: BookPositions?) -> TextPosition? {
        let saved = [positions?.reading, positions?.listening].compactMap(\.self)
        return saved.max { $0.updatedAt < $1.updatedAt }?.position
    }
}
