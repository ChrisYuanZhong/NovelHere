import BookLibrary
import CoreModel
import Listening
import ListeningContracts
import SwiftUI
import UniformTypeIdentifiers

/// 书架 (PLAN 2, 10): the books, the one read or listened to last first (Recently Read, the
/// default), newest import first or by title, with search, import from Files (an updated
/// file of a book on the shelf may replace it), and a long-press menu with the details and
/// delete. Tapping a book opens the reader.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    /// The order picked last; Recently Read for anyone who has not picked one.
    @AppStorage(LibrarySort.storageKey) private var sort = LibrarySort.initial
    @State private var query = ""
    @State private var progress = ShelfProgress()
    @State private var isPickingFiles = false
    @State private var detailsBook: BookRecord?
    @State private var bookToDelete: BookRecord?
    @State private var deletionFailure: BookDeletionFailure?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Library")
                .toolbar { toolbar }
        }
        .fileImporter(isPresented: $isPickingFiles, allowedContentTypes: [.plainText, .epub], allowsMultipleSelection: true) {
            result in
            if case .success(let urls) = result {
                Task { await importer.importFiles(urls, into: model) }
            }
        }
        .sheet(item: $detailsBook) { book in
            BookDetailsView(book: book)
        }
        .alert("Couldn't Delete the Book", isPresented: isShowingDeletionFailure, presenting: deletionFailure) { _ in
            Button("OK") {}
        } message: { failure in
            Text(failure.message)
        }
        .alert(importFailureTitle, isPresented: isShowingImportFailures) {
            Button("OK") {}
        } message: {
            Text(importFailureMessage)
        }
        .confirmationDialog(
            encodingTitle, isPresented: isAskingForEncoding, titleVisibility: .visible, presenting: importer.encodingQuestion
        ) { question in
            ForEach(TXTEncodingChoice.all) { choice in
                Button(choice.name) { importer.importAgain(question, encoding: choice.encoding, into: model) }
            }
            Button("Cancel", role: .cancel) { importer.discard(question) }
        } message: { _ in
            Text(BookImportFailure.encodingUndetermined.message)
        }
        // An alert, not a confirmation dialog: on iPhone, iOS 27 draws the dialog as a
        // popover, which leaves out its cancel button, and Keep Both is that button.
        .alert(replacementTitle, isPresented: isAskingToReplace, presenting: importer.replacementQuestion) { question in
            Button("Replace") { importer.replace(question, into: model) }
            Button("Keep Both", role: .cancel) {}
        } message: { _ in
            Text("The book already on the shelf takes the new file and keeps your reading and listening positions and its stored audio. The new copy is removed.")
        }
    }

    /// The app's one importer, which "Open in" uses too.
    private var importer: BookImporter { model.bookImporter }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        let books = sort.arranged(model.books, matching: query, activity: model.latestActivity)
        if model.books.isEmpty && !model.isImportingBook {
            ContentUnavailableView {
                Label("No Books", systemImage: "books.vertical")
            } description: {
                Text("Import TXT or EPUB books from the Files app.")
            } actions: {
                Button("Import Books") { isPickingFiles = true }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            List {
                if let status = importer.status {
                    ImportProgressRow(status: status)
                }
                ForEach(books) { book in
                    Button {
                        Task { await model.openReader(bookID: book.id) }
                    } label: {
                        BookRow(book: book, progress: progress)
                    }
                    .contextMenu {
                        Button("Details", systemImage: "info.circle") { detailsBook = book }
                        Button("Delete", systemImage: "trash", role: .destructive) { bookToDelete = book }
                    }
                    // On the row, so that the question points at the book it is about.
                    .confirmationDialog(
                        Text("Delete “\(book.metadata.title)”?"), isPresented: isAskingToDelete(book),
                        titleVisibility: .visible
                    ) {
                        Button("Delete", role: .destructive) { delete(book) }
                    } message: {
                        Text("The book, its reading position and its stored audio are deleted.")
                    }
                }
            }
            .listStyle(.plain)
            .searchable(text: $query, prompt: Text("Title or Author"))
            .overlay {
                if books.isEmpty && !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            // The HIG's standard More symbol holds the sort order inline, as Files and Notes
            // do; the HIG has no standard Sort symbol.
            Menu("More", systemImage: "ellipsis") {
                Picker("Sort By", selection: $sort) {
                    ForEach(LibrarySort.allCases) { order in
                        Text(order.label).tag(order)
                    }
                }
                .pickerStyle(.inline)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("Import Books", systemImage: "plus") { isPickingFiles = true }
        }
    }

    // MARK: - Deleting

    private func delete(_ book: BookRecord) {
        Task {
            do throws(BookDeletionFailure) {
                try await model.services.deleteBook(id: book.id)
            } catch {
                deletionFailure = error
            }
        }
    }

    private func isAskingToDelete(_ book: BookRecord) -> Binding<Bool> {
        Binding(get: { bookToDelete?.id == book.id }, set: { if !$0 { bookToDelete = nil } })
    }

    private var isShowingDeletionFailure: Binding<Bool> {
        Binding(get: { deletionFailure != nil }, set: { if !$0 { deletionFailure = nil } })
    }

    // MARK: - Import outcomes

    private var importFailureTitle: Text {
        guard importer.failures.count == 1, let failure = importer.failures.first else {
            return Text("Some Books Couldn't Be Imported")
        }
        return Text("Couldn't Import “\(failure.fileName)”")
    }

    /// The shared wording; with several files, one line each.
    private var importFailureMessage: String {
        if importer.failures.count == 1, let failure = importer.failures.first { return failure.message }
        return importer.failures
            .map { String(localized: "“\($0.fileName)”: \($0.message)") }
            .joined(separator: "\n")
    }

    /// After the questions, if any are asked: one presentation at a time.
    private var isShowingImportFailures: Binding<Bool> {
        Binding(
            get: {
                !importer.failures.isEmpty && importer.encodingQuestion == nil && importer.replacementQuestion == nil
            },
            set: { if !$0 { importer.failures = [] } })
    }

    private var encodingTitle: Text {
        Text("Choose an Encoding for “\(importer.encodingQuestion?.fileName ?? "")”")
    }

    private var isAskingForEncoding: Binding<Bool> {
        Binding(get: { importer.encodingQuestion != nil }, set: { if !$0 { importer.encodingQuestion = nil } })
    }

    private var replacementTitle: Text {
        Text("Replace “\(importer.replacementQuestion?.older.metadata.title ?? "")” with the New File?")
    }

    /// After the encoding question, if one is asked.
    private var isAskingToReplace: Binding<Bool> {
        Binding(
            get: { importer.replacementQuestion != nil && importer.encodingQuestion == nil },
            set: { if !$0 { importer.replacementQuestion = nil } })
    }
}
