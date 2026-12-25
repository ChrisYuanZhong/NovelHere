import BookLibrary
import CoreModel
import Listening
import ListeningContracts
import SwiftUI
import TTSPlanning
import UniformTypeIdentifiers

/// 书架 (PLAN 2, 10): the books, the one read or listened to last first (Recently Read, the
/// default), newest import first or by title, with search, import from Files (an updated
/// file of a book on the shelf may replace it), and a long-press menu with Download for
/// Offline…, the download's Pause or Resume, Show Downloads, the details and delete
/// (design-3 §2). Tapping a book opens the reader.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The order picked last; Recently Read for anyone who has not picked one.
    @AppStorage(LibrarySort.storageKey) private var sort = LibrarySort.initial
    /// The search field's text, and what the shelf is narrowed to: the field's committed
    /// text, without the letters an input method holds marked (`onCommittedTextChange`).
    @State private var query = ""
    @State private var searchedQuery = ""
    @State private var progress = ShelfProgress()
    /// The first books have been shown in their order: what changes from then on moves.
    @State private var hasShownShelf = false
    @State private var isPickingFiles = false
    @State private var detailsBook: BookRecord?
    /// The book of the Download sheet (design-3 §3).
    @State private var downloadBook: BookRecord?
    /// The book whose Downloads list is shown (Show Downloads).
    @State private var downloadsBook: BookRecord?
    @State private var bookToDelete: BookRecord?
    @State private var deletionFailure: BookDeletionFailure?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Library")
                .toolbar { toolbar }
                .onCommittedTextChange(of: query) { searchedQuery = $0 }
                .onChange(of: isShelfKnown, initial: true) { _, isKnown in
                    if isKnown { hasShownShelf = true }
                }
        }
        .fileImporter(isPresented: $isPickingFiles, allowedContentTypes: BookFileTypes.importable, allowsMultipleSelection: true) {
            result in
            if case .success(let urls) = result {
                Task { await importer.importFiles(urls, into: model) }
            }
        }
        .sheet(item: Binding(get: { model.scans.preview }, set: { value in
            if value == nil { model.scans.dismissPreview() }
        })) { job in
            OCRPreviewSheet(
                title: job.fileName,
                load: { [worker = model.scans.worker] language, page in
                    try await worker.preview(job, language: language, page: page)
                },
                confirm: { model.scans.confirm(job, language: $0, into: model) },
                importNativeOnly: job.hasNativeText ? {
                    model.scans.confirm(job, language: nil, nativeOnly: true, into: model)
                } : nil,
                cancel: { model.scans.dismissPreview() })
            .withAppEnvironment(model)
        }
        .sheet(item: $detailsBook) { book in
            BookDetailsView(book: book)
                .withAppEnvironment(model)
        }
        .sheet(item: $downloadBook) { book in
            DownloadSheet(bookID: book.id)
                .withAppEnvironment(model)
        }
        .sheet(item: $downloadsBook) { book in
            DownloadsSheet(bookID: book.id)
                .withAppEnvironment(model)
        }
        .alert("Couldn't Delete the Book", isPresented: isShowingDeletionFailure, presenting: deletionFailure) { _ in
            Button("OK") {}
        } message: { failure in
            Text(failure.message)
        }
        .alert(importOutcomeTitle, isPresented: isShowingImportOutcome) {
            Button("OK") {}
        } message: {
            Text(BookImporter.message(failures: importer.failures, duplicates: importer.duplicates))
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

    /// The first list came, and with it the books' activity, which orders them (a stream of
    /// its own: the books may come before it).
    private var isShelfKnown: Bool {
        model.hasReceivedBooks && (model.books.isEmpty || !model.latestActivity.isEmpty)
    }

    @ViewBuilder
    private var content: some View {
        let books = sort.arranged(model.books, matching: searchedQuery, activity: model.latestActivity)
        // The whole shelf's order, whatever is searched: rows move when it changes, not when
        // the search's results do.
        let shelfOrder = (searchedQuery.isEmpty
            ? books : sort.arranged(model.books, matching: "", activity: model.latestActivity)).map(\.id)
        let animation: Animation? = hasShownShelf && !reduceMotion ? .default : nil
        // Before the first list arrives the shelf is unknown, not empty: the empty list shows.
        if model.hasReceivedBooks && model.books.isEmpty && !model.isImportingBook && !model.scans.hasJobs {
            ContentUnavailableView {
                Label("No Books", systemImage: "books.vertical")
            } description: {
                Text("Import books from the Files app.")
            } actions: {
                Button("Import Books") { isPickingFiles = true }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            List {
                ScanRows()
                if importer.isRunning {
                    ImportProgressRow()
                }
                ForEach(books) { book in
                    Button {
                        Task { await model.openReader(bookID: book.id) }
                    } label: {
                        BookRow(book: book, progress: progress)
                    }
                    // Not the destructive role: it takes the row away at once, before the
                    // question (as in `DownloadsView`).
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Delete", systemImage: "trash") { bookToDelete = book }
                            .tint(.red)
                    }
                    .contextMenu {
                        LibraryDownloadMenuItems(
                            bookID: book.id, download: { downloadBook = book }, showDownloads: { downloadsBook = book })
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
                        // Built with every row's body, shown or not: the downloads are read
                        // only for the book being deleted, so the list doesn't follow every
                        // download record's change (review, 2026-11-30).
                        if bookToDelete?.id == book.id, model.downloads.hasDownloads(bookID: book.id) {
                            Text("The book, its reading position, bookmarks, replacements, stored audio and downloads are deleted.", comment: "Deleting a book that has downloads: they go with it (design-3 §2).")
                        } else {
                            Text("The book, its reading position, bookmarks, replacements and stored audio are deleted.", comment: "Deleting a book: what goes with it.")
                        }
                    }
                }
            }
            .listStyle(.plain)
            .animation(animation, value: shelfOrder)
            .animation(animation, value: importer.isRunning)
            // On an iPad, the same centered column as 听书 and 设置; an iPhone keeps the full width.
            .readableWidth()
            // A deleted book's outline is not kept.
            .onChange(of: model.books.count) { progress.keep(only: Set(model.books.map(\.id))) }
            .searchable(text: $query, prompt: Text("Title or Author"))
            .overlay {
                if books.isEmpty && !searchedQuery.isEmpty {
                    ContentUnavailableView.search(text: searchedQuery)
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            // The sort button: the standard arrow.up.arrow.down symbol at the bar's standard
            // size (no custom scaling), as the owner prefers (2026-11-30).
            Menu("Sort", systemImage: "arrow.up.arrow.down") {
                // An inline picker, alone or in a section, draws no heading in a menu on
                // iOS 27 (AS3): a titled section of checkmarked toggles does.
                Section("Sort By") {
                    ForEach(LibrarySort.allCases) { order in
                        Toggle(isOn: Binding(get: { sort == order }, set: { if $0 { sort = order } })) {
                            Text(order.label)
                        }
                    }
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("Import Books", systemImage: "plus") { isPickingFiles = true }
                // On the button that imports, so that on an iPad the question about a file
                // being imported points at it, not at the list.
                .confirmationDialog(
                    encodingTitle, isPresented: isAskingForEncoding, titleVisibility: .visible,
                    presenting: importer.encodingQuestion
                ) { question in
                    ForEach(TXTEncodingChoice.all) { choice in
                        Button(choice.name) { importer.importAgain(question, encoding: choice.encoding, into: model) }
                    }
                    Button("Cancel", role: .cancel) { importer.discard(question) }
                } message: { _ in
                    Text("The text encoding couldn't be recognized. Choose the one the file was saved in.", comment: "The question which encoding a TXT file has: picking one imports the file.")
                }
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

    private var importOutcomeTitle: Text {
        if importer.failures.isEmpty {
            return Text("Already in Your Library", comment: "Alert title when none of the chosen files failed but some are books already on the shelf; the message lists their titles.")
        }
        guard importer.failures.count == 1, let failure = importer.failures.first else {
            return Text("Some Books Couldn't Be Imported")
        }
        return Text("Couldn't Import “\(failure.fileName)”")
    }

    /// After the questions, if any are asked: one presentation at a time.
    private var isShowingImportOutcome: Binding<Bool> {
        Binding(
            get: {
                model.scans.preview == nil && !(importer.failures.isEmpty && importer.duplicates.isEmpty)
                    && importer.encodingQuestion == nil && importer.replacementQuestion == nil
            },
            set: {
                if !$0 {
                    importer.failures = []
                    importer.duplicates = []
                }
            })
    }

    private var encodingTitle: Text {
        Text("Choose an Encoding for “\(importer.encodingQuestion?.fileName ?? "")”")
    }

    private var isAskingForEncoding: Binding<Bool> {
        Binding(get: { model.scans.preview == nil && importer.encodingQuestion != nil }, set: { if !$0 { importer.encodingQuestion = nil } })
    }

    private var replacementTitle: Text {
        Text("Replace “\(importer.replacementQuestion?.older.metadata.title ?? "")” with the New File?")
    }

    /// After the encoding question, if one is asked.
    private var isAskingToReplace: Binding<Bool> {
        Binding(
            get: { model.scans.preview == nil && importer.replacementQuestion != nil && importer.encodingQuestion == nil },
            set: { if !$0 { importer.replacementQuestion = nil } })
    }
}

/// The long-press menu's download items (design-3 §2), in a view of their own so that only
/// the menu follows the downloads, not the shelf: Download for Offline…; Pause or Resume
/// Download while the book has an unfinished download (the running one, else the first
/// paused one); Show Downloads while it has any.
private struct LibraryDownloadMenuItems: View {
    let bookID: String
    let download: () -> Void
    let showDownloads: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        Button(action: download) {
            Label {
                Text("Download for Offline…", comment: "The library's long-press menu and 听书: open the Download sheet (design-3 §2).")
            } icon: {
                Image(systemName: "arrow.down.circle")
            }
        }
        if let unfinished = model.downloads.pausableDownload(bookID: bookID) {
            DownloadPauseResumeButton(record: unfinished)
        }
        if model.downloads.hasDownloads(bookID: bookID) {
            Button(action: showDownloads) {
                Label {
                    Text("Show Downloads", comment: "The library's long-press menu: the book's Downloads list (design-3 §2).")
                } icon: {
                    Image(systemName: "list.bullet")
                }
            }
        }
    }
}
