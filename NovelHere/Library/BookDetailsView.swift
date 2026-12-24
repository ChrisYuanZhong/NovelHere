import BookLibrary
import CoreModel
import Foundation
import Listening
import ListeningContracts
import SwiftUI

/// 详细信息 (PLAN 10, the library's long-press): format, chapters, file size and when the
/// book was imported, in a sheet; a TXT book's text encoding, which the user may change
/// (PLAN 4.2 "manual override"); and its Downloads ("2 · 640 MB", design-3 §2), which opens
/// the book's list.
struct BookDetailsView: View {
    let book: BookRecord
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var fileSize: Int64?
    @State private var recognized = false
    /// The book is being decoded again in another encoding.
    @State private var isChangingEncoding = false
    @State private var encodingFailure: BookImportFailure?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Title", value: current.metadata.title)
                    if let author = current.metadata.author, !author.isEmpty {
                        LabeledContent("Author", value: author)
                    }
                }
                Section {
                    LabeledContent("Format", value: formatName)
                    LabeledContent("Chapters", value: current.chapterCount.formatted())
                    LabeledContent("Size") {
                        if let fileSize {
                            Text(ByteCountText.string(fileSize))
                        } else {
                            Text(verbatim: "–")
                        }
                    }
                    LabeledContent("Imported", value: current.importedAt.formatted(date: .long, time: .shortened))
                }
                encodingSection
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
        .sheetDetents([.medium, .large])
        .task(id: book.id) {
            recognized = model.services.library.usedRecognition(for: book)
            fileSize = await BookFileSize.ofSource(of: book, in: model.services.library)
        }
        .alert("Couldn't Change the Encoding", isPresented: isShowingEncodingFailure, presenting: encodingFailure) { _ in
            Button("OK") {}
        } message: { failure in
            Text(failure.message)
        }
    }

    // MARK: - Text encoding

    /// The book as the shelf has it now: a change of encoding replaces its row.
    private var current: BookRecord {
        model.books.first { $0.id == book.id } ?? book
    }

    /// The encoding the TXT book was decoded with (`BookRecord.sourceEncoding`).
    private var currentEncoding: String.Encoding? {
        current.sourceEncoding.flatMap(TextEncodings.encoding(ianaName:))
    }

    /// A TXT book's encoding, from the list the import offers (`TXTEncodingChoice`; the one
    /// it was decoded with too, when that is another). Another choice decodes the stored
    /// file again (`BookLibrary.reimport`): positions, bookmarks and audio stay with their
    /// chapters, as when an updated file replaces a book.
    @ViewBuilder
    private var encodingSection: some View {
        if current.format == .txt, let encoding = currentEncoding {
            Section {
                if isChangingEncoding {
                    LabeledContent("Text Encoding") { ProgressView() }
                } else {
                    Picker("Text Encoding", selection: encodingSelection(current: encoding)) {
                        ForEach(Self.choices(including: encoding)) { choice in
                            Text(choice.name).tag(choice.id)
                        }
                    }
                }
            } footer: {
                Text("If the text shows the wrong characters, choose the encoding the file was saved in.")
            }
        }
    }

    /// The import's choices, and `encoding` when it is none of them.
    private static func choices(including encoding: String.Encoding) -> [TXTEncodingChoice] {
        let all = TXTEncodingChoice.all
        return all.contains { $0.encoding == encoding } ? all : all + [TXTEncodingChoice(encoding: encoding)]
    }

    private func encodingSelection(current encoding: String.Encoding) -> Binding<UInt> {
        Binding(
            get: { encoding.rawValue },
            set: { picked in
                guard picked != encoding.rawValue else { return }
                changeEncoding(to: String.Encoding(rawValue: picked))
            })
    }

    private func changeEncoding(to encoding: String.Encoding) {
        isChangingEncoding = true
        let library = model.services.library
        let bookID = book.id
        Task {
            do throws(BookImportFailure) {
                _ = try await library.reimport(bookID: bookID, options: BookImportOptions(txtEncoding: encoding))
            } catch {
                encodingFailure = error
            }
            isChangingEncoding = false
        }
    }

    private var isShowingEncodingFailure: Binding<Bool> {
        Binding(get: { encodingFailure != nil }, set: { if !$0 { encodingFailure = nil } })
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
        case .pdf: recognized ? "PDF (OCR)" : "PDF"
        case .fb2: "FB2"
        case .docx: "DOCX"
        case .rtf: "RTF"
        case .html: "HTML"
        case .markdown: "Markdown"
        }
    }
}
