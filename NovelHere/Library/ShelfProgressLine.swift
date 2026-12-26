import BookLibrary
import CoreModel
import Listening
import ListeningContracts
import SwiftUI

/// The progress line under a book on the shelf ("第3章 时间 · 12%", `ShelfProgress`), the one
/// part of the row that follows the book's position and outline.
struct ShelfProgressLine: View {
    private struct LoadKey: Equatable { let date: Date; let automatic: Bool }
    let book: BookRecord
    let mark: ShelfPositions.Mark
    let progress: ShelfProgress
    @Environment(AppModel.self) private var model

    @AppStorage private var automatic: Bool

    init(book: BookRecord, mark: ShelfPositions.Mark, progress: ShelfProgress) {
        self.book = book
        self.mark = mark
        self.progress = progress
        _automatic = AppStorage(wrappedValue: false, PDFContentsPreference.key(book.id))
    }

    var body: some View {
        Text(ShelfProgress.text(of: progress.outline(for: book.id), at: mark.position) ?? String(localized: "Not started"))
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            // "Not started" needs no outline, and reading one for every row that scrolls in
            // would push the playing book's out of the library's few kept ones: it is read
            // once the book has a position, also when its first comes while the row shows.
            .task(id: mark.position == nil ? nil : LoadKey(date: book.importedAt, automatic: automatic)) {
                guard mark.position != nil else { return }
                await progress.load(book, from: model.services.library)
            }
    }
}
