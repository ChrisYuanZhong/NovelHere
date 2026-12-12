import Listening
import Storage
import SwiftUI

/// 诊断日志 (PLAN 12): the on-device log, written to a text file and handed to the share
/// sheet. The facade's log holds no book text and no key; this screen says so.
struct DiagnosticsView: View {
    @Environment(AppModel.self) private var model
    @State private var file: URL?
    @State private var failure: String?

    var body: some View {
        Form {
            Section {
                Text("The log records how server voice requests went (outcome, status, timing) and playback events, so a problem can be traced. It contains no book text and no key.")
            }
            Section {
                if let file {
                    ShareLink(item: file) {
                        Label("Export Log", systemImage: "square.and.arrow.up")
                    }
                } else if let failure {
                    FailureLabel(text: failure)
                } else {
                    ProgressView()
                }
            }
        }
        .readableWidth()
        .navigationTitle("Diagnostics Log")
        .task { await prepare() }
    }

    /// Writes the log as it is now to a file in the temporary folder, under a dated name
    /// so a shared copy says when it was taken. Copies from earlier visits are removed first,
    /// so at most one is kept (not on leaving: a share target may still be reading it).
    private func prepare() async {
        let data: Data
        do throws(StorageError) {
            data = try await model.services.exportDiagnostics()
        } catch {
            failure = error.message
            return
        }
        // The user's own day: the ISO 8601 style is in UTC unless told otherwise.
        let day = Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        let url = URL.temporaryDirectory.appending(path: "\(Self.filePrefix)\(day).txt")
        Self.removeEarlierCopies()
        do {
            try data.write(to: url, options: .atomic)
            file = url
        } catch {
            failure = String(localized: "The log couldn't be written to a file.")
        }
    }

    private static let filePrefix = "NovelHere Diagnostics "

    private static func removeEarlierCopies() {
        let folder = URL.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        for name in names where name.hasPrefix(filePrefix) && name.hasSuffix(".txt") {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }
}
