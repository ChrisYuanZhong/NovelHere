import Listening
import ListeningShared
import SwiftUI
import TTSPlanning

/// 听书's Downloads section (design-3 §8.2): shown whenever any download exists, with or
/// without an open book. Keep Downloading in Background at the top while it applies; up to
/// three unfinished downloads in queue order, each with its book, state line, progress and a
/// Pause or Resume button (Download Next and Cancel Download… in its context menu); then All
/// Downloads with the total size.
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
                // Shows itself only while it applies, with its own line under it.
                KeepInBackgroundButton()
                ForEach(downloads.unfinished.prefix(Self.rowLimit)) { record in
                    row(record)
                }
                NavigationLink {
                    DownloadsView()
                } label: {
                    LabeledContent("All Downloads", value: StorageText.size(downloads.totalBytes))
                }
            } header: {
                Text("Downloads")
            } footer: {
                if downloads.isBackgroundUnavailable, !downloads.unfinished.isEmpty {
                    Text(verbatim: DownloadText.keepsGoingWhileOpen())
                }
            }
            .cancelDownloadConfirmation($canceling)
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
            pauseOrResume(record)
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
    }

    @ViewBuilder
    private func pauseOrResume(_ record: DownloadRecord) -> some View {
        if record.state == .paused {
            Button("Resume Download", systemImage: "arrow.clockwise.circle") {
                model.downloads.resume(record.id)
            }
            .labelStyle(.iconOnly)
            .font(.title2)
            .buttonStyle(.borderless)
        } else {
            Button("Pause Download", systemImage: "pause.circle") {
                model.downloads.pause(record.id)
            }
            .labelStyle(.iconOnly)
            .font(.title2)
            .buttonStyle(.borderless)
        }
    }
}
