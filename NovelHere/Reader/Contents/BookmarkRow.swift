import ListeningShared
import BookLibrary
import CoreModel
import Listening
import Storage
import SwiftUI

/// One bookmark: its chapter's title and the first words at the mark, read from the
/// chapter's display text when the row comes on screen (a book may have bookmarks in
/// hundreds of chapters; only the rows shown read theirs, and rows in one chapter share its
/// read, `BookmarkChapters`). The bookmark is a place of the stored text; its words are the
/// shown text's, from where that chapter's map puts the place (decision 121), and are read
/// again when the reader shows another text (`textVersion`).
struct BookmarkRow: View {
    let bookmark: Bookmark
    let chapters: BookmarkChapters
    /// The reader's `textVersion`.
    let textVersion: Int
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
        .task(id: Place(position: bookmark.position, textVersion: textVersion)) {
            guard
                let shown = await chapters.chapter(
                    bookmark.position.chapterIndex, of: bookmark.bookID, in: model.services.library, textVersion: textVersion)
            else { return }
            let outline = try? await model.services.library.outline(bookID: bookmark.bookID)
            let title = outline?.pdfNavigation.map { $0.entry(at: bookmark.position)?.title ?? "" } ?? shown.content.title
            chapter = (title, Self.snippet(of: shown, atStored: bookmark.position.utf16Offset))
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

    /// What the row's words are read for: the bookmark's place, in the text shown now.
    private struct Place: Hashable {
        let position: TextPosition
        let textVersion: Int
    }

    /// The words at a stored place of a chapter as it is shown: from where the chapter's map
    /// puts the place.
    static func snippet(of chapter: ShownChapter, atStored offset: Int) -> String {
        snippet(of: chapter.content.text, at: chapter.offsets.shown(fromStored: offset))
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
/// cannot be read is not kept. Each is read as the book shows it, with its map
/// (`BookLibrary.shownChapter`, decision 121); the reads of another text version go.
///
/// A read goes on only while a row waits for it (`Awaiters`): a chapter waits for the
/// book's replacements without a time limit, so one whose rows all went (scrolled away, the
/// sheet closed) is canceled, and the library stops matching for it.
final class BookmarkChapters {
    private typealias Read = Task<ShownChapter?, Never>

    static let kept = 4
    private var reads: [Int: Read] = [:]
    /// Least recently used first.
    private var order: [Int] = []
    /// The reads not finished, and the rows waiting for each.
    private var unfinished: Set<Read> = []
    private var awaiters = Awaiters<Read>()
    /// The reader's `textVersion` the reads were made under.
    private var textVersion = 0

    func chapter(_ index: Int, of bookID: String, in library: BookLibrary, textVersion: Int) async -> ShownChapter? {
        if textVersion != self.textVersion {
            self.textVersion = textVersion
            for read in unfinished { read.cancel() }
            unfinished = []
            reads = [:]
            order = []
        }
        let read: Read
        if let kept = reads[index] {
            read = kept
        } else {
            read = Task { try? await library.shownChapter(bookID: bookID, index: index) }
            unfinished.insert(read)
            reads[index] = read
        }
        order.removeAll { $0 == index }
        order.append(index)
        while order.count > Self.kept { reads[order.removeFirst()] = nil }
        let token = awaiters.join(read)
        let chapter = await withTaskCancellationHandler {
            await read.value
        } onCancel: {
            Task { @MainActor [weak self] in self?.left(read, token: token, chapter: index) }
        }
        _ = awaiters.leave(read, token: token)
        unfinished.remove(read)
        if chapter == nil, reads[index] == read {
            reads[index] = nil
            order.removeAll { $0 == index }
        }
        return chapter
    }

    /// A row's task was canceled: a read not finished that no row waits for is given up.
    private func left(_ read: Read, token: Int, chapter index: Int) {
        guard awaiters.leave(read, token: token), unfinished.remove(read) != nil else { return }
        read.cancel()
        if reads[index] == read {
            reads[index] = nil
            order.removeAll { $0 == index }
        }
    }
}
