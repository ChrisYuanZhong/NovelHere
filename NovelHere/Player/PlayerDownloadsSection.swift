import CoreModel
import Listening
import ListeningShared
import SwiftUI
import TTSPlanning

/// 听书's Downloads section (design-3 §8.2): shown whenever any download exists, with or
/// without an open book. Up to three unfinished downloads in queue order, each with its book, state line, progress and a
/// Pause or Resume button (Download Next and Cancel Download… in its context menu); then All
/// Downloads with the total size. Under them "Keeps going while NovelHere is open." with Keep
/// Downloading in Background when that applies (decision 115).
struct PlayerDownloadsSection: View {
    @Environment(AppModel.self) private var model
    /// The download whose Cancel Download… is being confirmed.
    @State private var canceling: DownloadRecord?

    /// How many unfinished downloads the section lists.
    static let rowLimit = 3

    var body: some View {
        let downloads = model.downloads
        if !downloads.records.isEmpty {
            Section {
                ForEach(downloads.unfinished.prefix(Self.rowLimit)) { record in
                    row(record)
                }
                // 听书's stack (`ListenDestination`), where a tapped notification opens the
                // same list.
                NavigationLink(value: ListenDestination.downloads) {
                    LabeledContent("All Downloads", value: ByteCountText.string(downloads.totalBytes))
                }
                .followsStorageFigures()
            } header: {
                Text("Downloads")
            } footer: {
                if downloads.keepsGoingOnlyWhileOpen(downloads.unfinished) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: DownloadText.keepsGoingWhileOpen())
                        // Decision 115: a tap asks for background time.
                        KeepDownloadingInBackgroundButton(records: downloads.unfinished)
                    }
                }
            }
        }
    }

    private func row(_ record: DownloadRecord) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: record.bookTitle)
                    .lineLimit(2)
                Text(verbatim: DownloadText.stateLine(record))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                ProgressView(value: record.doneFraction)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: record.bookTitle))
            .accessibilityValue(Text(verbatim: DownloadText.stateLine(record, spoken: true)))
            Spacer(minLength: 0)
            DownloadPauseResumeButton(record: record)
                .labelStyle(.iconOnly)
                .font(.title2)
                .buttonStyle(IconButtonStyle())
        }
        .contextMenu {
            if record.activity == .queued {
                Button("Download Next", systemImage: "arrow.up.to.line") {
                    model.downloads.downloadNext(record.id)
                }
            }
            Button("Cancel Download…", systemImage: "xmark.circle", role: .destructive) {
                canceling = record
            }
        }
        // On the row, so that on an iPad the question points at the download it is about.
        .cancelDownloadConfirmation(Binding(
            get: { canceling?.id == record.id ? canceling : nil },
            set: { canceling = $0 }))
    }
}

/// A borderless icon button whose hit region is at least 44 points square, not the glyph's
/// own frame; the rest of the row is no button.
private struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.tint)
            .opacity(configuration.isPressed ? 0.4 : 1)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
    }
}
