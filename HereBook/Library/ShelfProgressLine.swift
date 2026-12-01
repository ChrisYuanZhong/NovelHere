import SwiftUI

/// The progress line under a book on the shelf ("第3章 时间 · 12%", `ShelfProgress`), the one
/// part of the row that follows the book's position and outline.
struct ShelfProgressLine: View {
    let mark: ShelfPositions.Mark
    let outline: ShelfProgress.Outline

    var body: some View {
        Text(ShelfProgress.text(of: outline, at: mark.position) ?? String(localized: "Not started"))
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
    }
}
