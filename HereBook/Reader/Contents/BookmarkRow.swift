import BookLibrary
import CoreModel
import Listening
import Storage
import SwiftUI

/// One bookmark: its chapter's title and the first words at the mark, read from the
/// chapter's display text when the row comes on screen (a book may have bookmarks in
/// hundreds of chapters; only the rows shown read theirs).
struct BookmarkRow: View {
    let bookmark: Bookmark
    @Environment(AppModel.self) private var model
    @State private var chapter: (title: String, snippet: String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let chapter, !chapter.title.isEmpty {
                    Text(verbatim: chapter.title)
                } else {
                    Text("Chapter \(bookmark.position.chapterIndex + 1)")
                }
            }
            .font(.headline)
            Text(verbatim: chapter?.snippet ?? " ")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
        .task(id: bookmark.position) {
            let library = model.services.library
            guard let content = try? await library.displayChapter(bookID: bookmark.bookID, index: bookmark.position.chapterIndex)
            else { return }
            chapter = (content.title, Self.snippet(of: content.text, at: bookmark.position.utf16Offset))
        }
    }

    /// The units of the snippet: about two lines of Chinese at the sheet's text size.
    static let snippetUnits = 60

    /// The text from `offset` on, on one line: line breaks folded into spaces, image
    /// placeholders left out, never half a surrogate pair at the end, "…" when it goes on.
    static func snippet(of text: String, at offset: Int) -> String {
        let units = Array(text.utf16)
        let lower = min(max(offset, 0), units.count)
        var upper = min(lower + snippetUnits, units.count)
        if upper < units.count, UTF16.isTrailSurrogate(units[upper]) { upper += 1 }
        var output: [UInt16] = []
        for unit in units[lower..<upper] {
            switch unit {
            case 0x0A, 0x0D: if output.last != 0x20 { output.append(0x20) }
            case 0xFFFC: break
            default: output.append(unit)
            }
        }
        let snippet = String(decoding: output, as: UTF16.self).trimmingCharacters(in: .whitespaces)
        return upper < units.count ? snippet + "…" : snippet
    }
}
