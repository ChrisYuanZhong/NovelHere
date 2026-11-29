import BookLibrary
import SwiftUI

/// The row at the top of the library while a book is imported or updated: which file or
/// book, which stage, and the chapters converted once the count is known.
struct ImportProgressRow: View {
    let status: BookImporter.Status

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline)
                .lineLimit(2)
            if let fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        if status.isReplacing {
            return String(localized: "Updating “\(status.fileName)”")
        }
        if status.fileCount > 1 {
            return String(localized: "Importing “\(status.fileName)” (\(status.fileNumber) of \(status.fileCount))")
        }
        return String(localized: "Importing “\(status.fileName)”")
    }

    private var detail: String {
        let progress = status.progress
        switch progress.stage {
        case .reading:
            return String(localized: "Reading the file…")
        case .converting:
            guard let count = progress.chapterCount else { return String(localized: "Converting chapters…") }
            return String(localized: "Converting chapter \(progress.convertedChapters) of \(count)…")
        case .writing:
            return String(localized: "Saving to the library…")
        case .finished:
            return String(localized: "Done")
        }
    }

    /// Converting is the long part; the bar fills with it.
    private var fraction: Double? {
        let progress = status.progress
        guard let count = progress.chapterCount, count > 0 else { return nil }
        switch progress.stage {
        case .reading: return nil
        case .converting: return Double(progress.convertedChapters) / Double(count)
        case .writing, .finished: return 1
        }
    }
}
