import Listening
import SwiftUI
import TTSPlanning

// The Downloads confirmations (design-3 §7.5): Cancel Download… with Keep Downloaded Part
// first, and Delete with the size and what downloading it again costs. Delete is always
// confirmed, because the audio counted against the monthly allowance. Each acts through `model.downloads`.

extension View {
    /// "Cancel This Download?": Keep Downloaded Part, Delete Downloaded Part, Don't Cancel.
    /// Shown while `record` is set; attach it to the row it is about.
    func cancelDownloadConfirmation(_ record: Binding<DownloadRecord?>) -> some View {
        modifier(CancelDownloadConfirmation(record: record))
    }

    /// "Delete This Download?": Delete Download, Cancel.
    func deleteDownloadConfirmation(_ record: Binding<DownloadRecord?>) -> some View {
        modifier(DeleteDownloadConfirmation(record: record))
    }

    /// Delete All… of one book: "Delete 3 Downloads?" with the sizes summed.
    func deleteAllDownloadsConfirmation(
        isPresented: Binding<Bool>, bookID: String, records: [DownloadRecord]
    ) -> some View {
        modifier(DeleteAllDownloadsConfirmation(isPresented: isPresented, bookID: bookID, records: records))
    }
}

private struct CancelDownloadConfirmation: ViewModifier {
    @Binding var record: DownloadRecord?
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.confirmationDialog(
            Text("Cancel This Download?", comment: "Confirmation title of Cancel Download… for an unfinished download (design-3 §7.5)."),
            isPresented: Binding(get: { record != nil }, set: { if !$0 { record = nil } }),
            titleVisibility: .visible, presenting: record
        ) { record in
            Button {
                model.downloads.cancel(record.id, keepingAudio: true)
            } label: {
                Text("Keep Downloaded Part", comment: "Cancel This Download?: end the download after what is already downloaded, which stays (design-3 §7.5).")
            }
            Button(role: .destructive) {
                model.downloads.cancel(record.id, keepingAudio: false)
            } label: {
                Text("Delete Downloaded Part", comment: "Cancel This Download?: delete what was downloaded too (design-3 §7.5).")
            }
            Button(role: .cancel) {
            } label: {
                Text("Don't Cancel", comment: "Cancel This Download?: keep downloading (design-3 §7.5).")
            }
        } message: { record in
            Text(DownloadText.cancelMessage(record))
        }
    }
}

private struct DeleteDownloadConfirmation: ViewModifier {
    @Binding var record: DownloadRecord?
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.confirmationDialog(
            Text("Delete This Download?", comment: "Confirmation title of deleting one download (design-3 §7.5)."),
            isPresented: Binding(get: { record != nil }, set: { if !$0 { record = nil } }),
            titleVisibility: .visible, presenting: record
        ) { record in
            Button(role: .destructive) {
                model.downloads.delete(record.id)
            } label: {
                Text("Delete Download", comment: "Delete This Download?: the destructive button (design-3 §7.5).")
            }
            Button("Cancel", role: .cancel) {}
        } message: { record in
            Text(DownloadText.deleteMessage(
                seconds: record.listeningSeconds, bytes: record.byteCount,
                share: DownloadText.redownloadShare([record], allowance: model.redownloadAllowance([record]))))
        }
    }
}

private struct DeleteAllDownloadsConfirmation: ViewModifier {
    @Binding var isPresented: Bool
    let bookID: String
    let records: [DownloadRecord]
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.confirmationDialog(
            Text(DownloadText.deleteAllTitle(count: records.count)), isPresented: $isPresented, titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                model.downloads.deleteAll(bookID: bookID)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(DownloadText.deleteMessage(
                seconds: records.reduce(0) { $0 + $1.listeningSeconds }, bytes: model.downloads.bytes(of: records),
                share: DownloadText.redownloadShare(records, allowance: model.redownloadAllowance(records))))
        }
    }
}

private extension AppModel {
    /// The allowance the Delete confirmations' cost is a share of (`redownloadAllowance`).
    func redownloadAllowance(_ records: [DownloadRecord]) -> Int? {
        DownloadText.redownloadAllowance(records, configs: configs, usage: usage)
    }
}
