import CoreModel
import Foundation
import Listening
import ListeningContracts
import SwiftUI

/// 详细信息 (PLAN 10, the library's long-press): format, chapters, file size and when the
/// book was imported, in a sheet; and its Downloads ("2 · 640 MB", design-3 §2), which opens
/// the book's list.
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
                            Text(ByteCountText.string(fileSize))
                        } else {
                            Text(verbatim: "–")
                        }
                    }
                    LabeledContent("Imported", value: book.importedAt.formatted(date: .long, time: .shortened))
                }
                downloadsSection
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

    /// The book's downloads, when it has any: how many and their size.
    @ViewBuilder
    private var downloadsSection: some View {
        let records = model.downloads.records(bookID: book.id)
        if !records.isEmpty {
            Section {
                NavigationLink {
                    DownloadsView(bookID: book.id)
                } label: {
                    LabeledContent {
                        Text(records.count.formatted() + " · " + DownloadText.bytes(model.downloads.bytes(of: records)))
                    } label: {
                        Text("Downloads", comment: "The feature's name and its list's title (design-3 §2); the short-term setting stays Buffer Ahead.")
                    }
                }
            }
        }
    }

    private var formatName: String {
        switch book.format {
        case .txt: "TXT"
        case .epub: "EPUB"
        case .mobi: "MOBI"
        case .azw3: "AZW3"
        case .pdf: "PDF"
        case .fb2: "FB2"
        case .docx: "DOCX"
        case .rtf: "RTF"
        case .html: "HTML"
        case .markdown: "Markdown"
        }
    }
}
