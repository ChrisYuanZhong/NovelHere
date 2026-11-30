import Listening
import ListeningShared
import SwiftUI
import TTSPlanning

/// The Downloads list (design-3 §8.3), of every book or of one (`bookID`): unfinished
/// downloads in queue order, then finished ones, newest first. The header has the count, the
/// total size, the free space and the signing line. Swipe left to delete (confirmed), right
/// to pause or resume; Download Next on a queued one. Tapping a row opens its detail.
/// Shown inside a navigation stack (Settings → Storage, 听书, or the library's sheet).
struct DownloadsView: View {
    var bookID: String? = nil
    @Environment(AppModel.self) private var model
    @State private var toDelete: DownloadRecord?
    @State private var toCancel: DownloadRecord?
    @State private var isDeletingAll = false

    var body: some View {
        let records = model.downloads.records(bookID: bookID)
        List {
            if !records.isEmpty {
                Section {
                    KeepInBackgroundButton()
                    ForEach(records) { record in
                        row(record)
                    }
                } header: {
                    header(records)
                } footer: {
                    footer(records)
                }
            }
        }
        .overlay {
            if records.isEmpty && model.downloads.isLoaded {
                ContentUnavailableView {
                    Label {
                        Text("No Downloads", comment: "The Downloads list is empty (design-3 §8.3).")
                    } icon: {
                        Image(systemName: "arrow.down.circle")
                    }
                } description: {
                    Text("To listen without internet, long-press a book in the library and choose Download for Offline.", comment: "The Downloads list is empty (design-3 §8.3).")
                }
            }
        }
        .navigationTitle(Text("Downloads", comment: "The feature's name and its list's title (design-3 §2); the short-term setting stays Buffer Ahead."))
        .navigationSubtitle(subtitle(records))
        .toolbar {
            if let bookID, !records.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) {
                        isDeletingAll = true
                    } label: {
                        Text("Delete All…", comment: "The Downloads list of one book: delete every download of the book, after one confirmation (design-3 §8.3).")
                    }
                    .deleteAllDownloadsConfirmation(isPresented: $isDeletingAll, bookID: bookID, records: records)
                }
            }
        }
        // On the list: a dialog on a row does not survive the swipe action closing.
        .deleteDownloadConfirmation($toDelete)
        .cancelDownloadConfirmation($toCancel)
        .task { await model.downloads.refreshStorage() }
    }

    private func row(_ record: DownloadRecord) -> some View {
        NavigationLink {
            DownloadDetailView(id: record.id)
        } label: {
            DownloadRow(record: record, showsTitle: bookID == nil)
        }
        // Not the destructive role: that role removes the row at once, before the
        // confirmation, and the dialog never shows (seen on iOS 27).
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                toDelete = record
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .tint(.red)
        }
        .swipeActions(edge: .leading) {
            if record.isUnfinished {
                pauseOrResume(record)
                    .tint(record.state == .paused ? .accentColor : .orange)
            }
        }
        .contextMenu {
            if record.isUnfinished {
                pauseOrResume(record)
                if record.activity == .queued {
                    Button {
                        model.downloads.downloadNext(record.id)
                    } label: {
                        Label {
                            Text("Download Next", comment: "Move a waiting download right behind the running one; nothing is interrupted (design-3 §8.3).")
                        } icon: {
                            Image(systemName: "arrow.up.to.line")
                        }
                    }
                }
                Button(role: .destructive) {
                    toCancel = record
                } label: {
                    Label {
                        Text("Cancel Download…", comment: "Cancel an unfinished download; the confirmation offers to keep what is downloaded (design-3 §7.5).")
                    } icon: {
                        Image(systemName: "xmark.circle")
                    }
                }
            } else {
                Button(role: .destructive) {
                    toDelete = record
                } label: {
                    Label {
                        Text("Delete Download…", comment: "Delete a finished download, after a confirmation (design-3 §7.5).")
                    } icon: {
                        Image(systemName: "trash")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func pauseOrResume(_ record: DownloadRecord) -> some View {
        if record.state == .paused {
            Button {
                model.downloads.resume(record.id)
            } label: {
                Label {
                    Text("Resume Download", comment: "Resume a paused download; it goes to the back of the queue (design-3 §2, §8.3).")
                } icon: {
                    Image(systemName: "arrow.clockwise.circle")
                }
            }
        } else {
            Button {
                model.downloads.pause(record.id)
            } label: {
                Label {
                    Text("Pause Download", comment: "Pause a running or waiting download (design-3 §2, §8.3).")
                } icon: {
                    Image(systemName: "pause.circle")
                }
            }
        }
    }

    private func header(_ records: [DownloadRecord]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(DownloadText.listHeader(count: records.count, bytes: bytes(records)))
            if let free = model.downloads.storage.freeBytes {
                Text(DownloadText.freeSpace(free))
            }
            ProvisioningExpiryLine()
        }
        .textCase(nil)
    }

    @ViewBuilder
    private func footer(_ records: [DownloadRecord]) -> some View {
        let lines = footerLines(records)
        if !lines.isEmpty {
            Text(DownloadText.sentences(lines))
        }
    }

    private func footerLines(_ records: [DownloadRecord]) -> [String] {
        var lines: [String] = []
        if model.downloads.isBackgroundUnavailable && records.contains(where: \.isUnfinished) {
            lines.append(DownloadText.keepsGoingWhileOpen())
        }
        if bookID == nil && records.count > 1 {
            lines.append(DownloadText.sharedFooter())
        }
        return lines
    }

    /// The whole list's total counts a shared piece once; one book's list sums its records.
    private func bytes(_ records: [DownloadRecord]) -> Int64 {
        bookID == nil ? model.downloads.totalBytes : model.downloads.bytes(of: records)
    }

    private func subtitle(_ records: [DownloadRecord]) -> Text {
        guard bookID != nil, let title = records.first?.bookTitle else { return Text(verbatim: "") }
        return Text(verbatim: title)
    }
}

/// One book's Downloads list in a sheet of its own (the library's Show Downloads), with Done.
struct DownloadsSheet: View {
    let bookID: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DownloadsView(bookID: bookID)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}
