import BookLibrary
import CoreModel
import Listening
import Storage
import SwiftUI

/// One bookmark: its chapter's title and the first words at the mark, read from the
/// chapter's display text when the row comes on screen (a book may have bookmarks in
/// hundreds of chapters; only the rows shown read theirs, and rows in one chapter share its
/// read, `BookmarkChapters`).
struct BookmarkRow: View {
    let bookmark: Bookmark
    let chapters: BookmarkChapters
    /// The book's untitled chapters, for "Part N".
    let untitled: UntitledParts?
    @Environment(AppModel.self) private var model
    @State private var chapter: (title: String, snippet: String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: chapterName)
                .font(.headline)
            Text(verbatim: chapter?.snippet ?? " ")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
        .task(id: bookmark.position) {
            guard let content = await chapters.chapter(bookmark.position.chapterIndex, of: bookmark.bookID, in: model.services.library)
            else { return }
            chapter = (content.title, Self.snippet(of: content.text, at: bookmark.position.utf16Offset))
        }
    }

    /// The chapter's title, or "Part N" for an untitled one (`ChapterLabel`); a blank line
    /// while neither the chapter nor the book's parts are read, as the snippet's.
    private var chapterName: String {
        let index = bookmark.position.chapterIndex
        if let chapter { return ChapterLabel.name(chapter.title, index: index, parts: untitled) }
        if let number = untitled?.number(ofChapter: index) { return ChapterLabel.part(number) }
        return " "
    }

    /// The units of the snippet: about two lines of Chinese at the sheet's text size.
    static let snippetUnits = 60

    /// The text from `offset` on, on one line: line breaks folded into spaces, image
    /// placeholders left out, never half a surrogate pair at the end, "…" when it goes on.
    /// Only the snippet's units are read, not the chapter's.
    static func snippet(of text: String, at offset: Int) -> String {
        let units = text.utf16
        let lower = units.index(units.startIndex, offsetBy: max(offset, 0), limitedBy: units.endIndex) ?? units.endIndex
        var upper = units.index(lower, offsetBy: snippetUnits, limitedBy: units.endIndex) ?? units.endIndex
        if upper < units.endIndex, UTF16.isTrailSurrogate(units[upper]) { upper = units.index(after: upper) }
        var output: [UInt16] = []
        for unit in units[lower..<upper] {
            switch unit {
            case 0x0A, 0x0D: if output.last != 0x20 { output.append(0x20) }
            case 0xFFFC: break
            default: output.append(unit)
            }
        }
        let snippet = String(decoding: output, as: UTF16.self).trimmingCharacters(in: .whitespaces)
        return upper < units.endIndex ? snippet + "…" : snippet
    }
}

/// The chapters a bookmark list's rows read their titles and snippets from, shared by the
/// rows of one list, so bookmarks in one chapter read it once. The rows are in reading order,
/// so the rows on screen need a few chapters at a time: the last `kept` stay. A chapter that
/// cannot be read is not kept.
final class BookmarkChapters {
    typealias Chapter = (title: String, text: String)

    static let kept = 4
    private var reads: [Int: Task<Chapter?, Never>] = [:]
    /// Least recently used first.
    private var order: [Int] = []

    func chapter(_ index: Int, of bookID: String, in library: BookLibrary) async -> Chapter? {
        let read = reads[index] ?? Task {
            guard let content = try? await library.displayChapter(bookID: bookID, index: index) else { return nil }
            return (content.title, content.text)
        }
        reads[index] = read
        order.removeAll { $0 == index }
        order.append(index)
        while order.count > Self.kept { reads[order.removeFirst()] = nil }
        let chapter = await read.value
        if chapter == nil, reads[index] == read {
            reads[index] = nil
            order.removeAll { $0 == index }
        }
        return chapter
    }
}
