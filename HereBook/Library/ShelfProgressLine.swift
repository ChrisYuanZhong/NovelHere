import CoreModel
import ListeningContracts
import SwiftUI

/// The progress line under a book on the shelf ("第3章 时间 · 12%", `ShelfProgress`), the one
/// part of the row that follows the book's position.
struct ShelfProgressLine: View {
    let book: BookRecord
    let mark: ShelfPositions.Mark
    let progress: ShelfProgress

    var body: some View {
        Text(progress.text(for: book, at: mark.position) ?? String(localized: "Not started"))
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
    }
}
