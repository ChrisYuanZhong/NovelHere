import Listening
import SwiftUI
import TTSPlanning

/// One download in the list (design-3 §8.3): the book (left out in a book's own list), its
/// bar, "Xiaoxiao · 1.2× · 15 hr · 324 MB", the state line, and the Play First note when its
/// voice or speed differs from the current ones. VoiceOver reads the state as the row's value.
struct DownloadRow: View {
    let record: DownloadRecord
    var showsTitle = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if showsTitle {
                Text(record.bookTitle)
                    .font(.headline)
                    .lineLimit(2)
            }
            DownloadRecordBar(record: record)
                .padding(.vertical, 2)
            Text(DownloadText.summaryLine(record))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(DownloadText.stateLine(record))
                .font(.subheadline)
                .foregroundStyle(record.state == .finished ? .secondary : .primary)
            if let moved = DownloadText.movedOnLine(record) {
                Text(moved)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let note = DownloadText.note(record) {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(value))
    }

    private var label: String {
        let summary = DownloadText.summaryLine(record, spoken: true)
        return showsTitle ? record.bookTitle + ", " + summary : summary
    }

    private var value: String {
        [DownloadText.stateLine(record, spoken: true), DownloadText.movedOnLine(record), DownloadText.note(record)]
            .compactMap(\.self)
            .joined(separator: ", ")
    }
}
