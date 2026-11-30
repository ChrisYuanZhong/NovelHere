import SwiftUI

/// The trailing download glyph of a book on the shelf (design-3 §8.1). It observes its own
/// book's mark (`DownloadsModel.ShelfMark`), so a progress tick re-renders this view only,
/// not the shelf. Nothing shows for a book with no download.
struct ShelfDownloadIndicator: View {
    let mark: DownloadsModel.ShelfMark

    var body: some View {
        if let summary = mark.summary {
            DownloadRing(summary: summary)
        }
    }
}
