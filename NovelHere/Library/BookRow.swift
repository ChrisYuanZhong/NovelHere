import CoreModel
import Listening
import ListeningContracts
import SwiftUI

/// One book on the shelf: cover, title, author, how far the user is, and its download ring
/// (design-3 §8.1). The row reads no position or download itself (`ShelfProgressLine` and
/// `ShelfDownloadIndicator` do), so a position that moves at every sentence, or a download's
/// progress, re-renders that part only.
struct BookRow: View {
    let book: BookRecord
    let progress: ShelfProgress
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 12) {
            BookCoverView(
                bookID: book.id, title: book.metadata.title, author: book.metadata.author,
                size: CGSize(width: 48, height: 68))
            VStack(alignment: .leading, spacing: 2) {
                Text(book.metadata.title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    // Wrapped in full at accessibility sizes, where two lines hold a few words.
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                if let author = book.metadata.author, !author.isEmpty {
                    Text(author)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }
                ShelfProgressLine(mark: model.shelf.mark(for: book.id), outline: progress.outline(for: book.id))
            }
            Spacer(minLength: 8)
            ShelfDownloadIndicator(mark: model.downloads.mark(for: book.id))
        }
        .accessibilityElement(children: .combine)
        .task(id: book.importedAt) {
            await progress.load(book, from: model.services.library)
        }
    }
}
