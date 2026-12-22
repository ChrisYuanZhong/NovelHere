import CoreModel
import Listening
import Storage
import SwiftUI

/// The bookmarks segment: the book's bookmarks in reading order, each with its chapter's
/// title and the text it marks, as the facade finds them again after a re-import
/// (`NovelHereServices.bookmarks`), places of the stored text (decision 121), which is what
/// `onChoose` takes here. Choosing one goes there; a swipe deletes it. With none,
/// it says how to add one and offers to bookmark the page under the sheet.
struct BookmarkList: View {
    let reader: any ReaderNavigating
    let bookID: String
    let untitled: UntitledParts?
    let onChoose: (TextPosition, Range<Int>?) -> Void
    @Environment(AppModel.self) private var model
    /// Nil until the first list arrives.
    @State private var bookmarks: [Bookmark]?
    /// The chapters the rows read, shared among them.
    @State private var chapters = BookmarkChapters()

    var body: some View {
        Group {
            if let bookmarks, !bookmarks.isEmpty {
                List {
                    ForEach(bookmarks) { bookmark in
                        Button {
                            onChoose(bookmark.position, nil)
                        } label: {
                            BookmarkRow(
                                bookmark: bookmark, chapters: chapters, textVersion: reader.textVersion, untitled: untitled)
                        }
                        .tint(.primary)
                    }
                    .onDelete(perform: delete)
                }
                .listStyle(.plain)
            } else if bookmarks != nil {
                ContentUnavailableView {
                    Label("No Bookmarks", systemImage: "bookmark")
                } description: {
                    Text("Tap Add Bookmark, or the bookmark button at the top of the page, to mark your place.")
                } actions: {
                    // Bordered: a bare text link here is 17 points tall, far under 44.
                    Button("Add Bookmark") { Task { await reader.toggleBookmarkHere() } }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .disabled(reader.isBookmarkedHere)
                }
            } else {
                DelayedProgressView()
            }
        }
        .task {
            for await list in model.services.bookmarks(bookID: bookID) {
                bookmarks = list
            }
        }
    }

    /// Gone from the list at once, as the swipe shows; the stream then agrees. A delete that
    /// fails is in the diagnostics log, and the bookmark is back the next time the sheet opens.
    private func delete(at offsets: IndexSet) {
        guard let removed = bookmarks.map({ list in offsets.map { list[$0] } }) else { return }
        bookmarks?.remove(atOffsets: offsets)
        let services = model.services
        Task {
            for bookmark in removed { await services.removeBookmark(id: bookmark.id) }
        }
    }
}
