import BookLibrary
import SwiftUI

/// The row at the top of the library while a book is imported or updated: which file or
/// book, which stage, and the chapters converted once the count is known. It reads the
/// importer's status itself, so only the row follows the progress (once per chapter), not
/// the library.
struct ImportProgressRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let status = model.bookImporter.status {
            VStack(alignment: .leading, spacing: 6) {
                Text(Self.title(status))
                    .font(.subheadline)
                    .lineLimit(2)
                if let fraction = Self.fraction(status) {
                    ProgressView(value: fraction)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(Self.detail(status))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }
    }

    private static func title(_ status: BookImporter.Status) -> String {
        if status.isReplacing {
            return String(localized: "Updating “\(status.fileName)”")
        }
        if status.fileCount > 1 {
            return String(localized: "Importing “\(status.fileName)” (\(status.fileNumber) of \(status.fileCount))")
        }
        return String(localized: "Importing “\(status.fileName)”")
    }

    private static func detail(_ status: BookImporter.Status) -> String {
        let progress = status.progress
        switch progress.stage {
        case .recognizing(let done, let count):
            return String(localized: "\(done) of \(count) pages recognized")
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
    private static func fraction(_ status: BookImporter.Status) -> Double? {
        let progress = status.progress
        guard let count = progress.chapterCount, count > 0 else { return nil }
        switch progress.stage {
        case .recognizing(let done, let total): return Double(done) / Double(max(1, total))
        case .reading: return nil
        case .converting: return Double(progress.convertedChapters) / Double(count)
        case .writing, .finished: return 1
        }
    }
}
