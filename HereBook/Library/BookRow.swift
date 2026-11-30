import CoreModel
import Listening
import ListeningContracts
import SwiftUI

/// One book on the shelf: cover, title, author and how far the user is. The row reads no
/// position itself (`ShelfProgressLine` does), so a position that moves at every sentence
/// re-renders that line only.
struct BookRow: View {
    let book: BookRecord
    let progress: ShelfProgress
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            BookCoverView(bookID: book.id, size: CGSize(width: 48, height: 68))
            VStack(alignment: .leading, spacing: 2) {
                Text(book.metadata.title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if let author = book.metadata.author, !author.isEmpty {
                    Text(author)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                ShelfProgressLine(book: book, mark: model.shelf.mark(for: book.id), progress: progress)
            }
        }
        .accessibilityElement(children: .combine)
        .task(id: book) {
            await progress.load(book, from: model.services.library)
        }
    }
}
