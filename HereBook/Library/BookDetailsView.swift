import CoreModel
import Foundation
import Listening
import ListeningContracts
import SwiftUI

/// 详细信息 (PLAN 10, the library's long-press): format, chapters, file size and when the
/// book was imported, in a sheet.
struct BookDetailsView: View {
    let book: BookRecord
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var fileSize: Int64?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Title", value: book.metadata.title)
                    if let author = book.metadata.author, !author.isEmpty {
                        LabeledContent("Author", value: author)
                    }
                }
                Section {
                    LabeledContent("Format", value: formatName)
                    LabeledContent("Chapters", value: book.chapterCount.formatted())
                    LabeledContent("Size") {
                        if let fileSize {
                            Text(fileSize.formatted(.byteCount(style: .file)))
                        } else {
                            Text(verbatim: "–")
                        }
                    }
                    LabeledContent("Imported", value: book.importedAt.formatted(date: .long, time: .shortened))
                }
            }
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task(id: book.id) {
            fileSize = await BookFileSize.ofSource(of: book, in: model.services.library)
        }
    }

    private var formatName: String {
        switch book.format {
        case .txt: "TXT"
        case .epub: "EPUB"
        }
    }
}
