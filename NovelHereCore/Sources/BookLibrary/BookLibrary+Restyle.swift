import CoreModel
import Foundation
import ListeningContracts

// The launch's restyle (decision 70): books imported before the book's own formatting was
// kept get the style runs today's importers make, from their kept sources, without being
// imported again. Their text does not change, so positions, bookmarks, stored audio and
// downloads are untouched.

extension BookLibrary {
    /// Which importers this build's style runs come from (`BookRecord.styleVersion`, stored
    /// with every import and re-import). Raise it when an importer change makes the runs of
    /// books already on the shelf worth making again: `restyleBooks` recomputes them at the
    /// next launch. 1: the book's own formatting (decision 70).
    public static let currentStyleVersion = 1

    /// What one `restyleBooks` run did.
    public struct RestyleSummary: Sendable, Equatable {
        /// Books brought to `currentStyleVersion`.
        public var books = 0
        /// Chapters whose style runs were replaced.
        public var chapters = 0
        /// Chapters of those books that the source no longer converts to their stored text
        /// (another normalization since), or no longer converts at all: they keep their runs.
        public var keptChapters = 0
        /// Books whose source could not be read or converted, each with a line in the
        /// diagnostics log (see `restyleBooks`). Their rows stay as they were; they keep
        /// their old version when a later launch may read the source, and take the current
        /// one when no launch of this build can.
        public var failedBooks = 0
        /// The run stopped because its task was canceled: the books not reached, and the one
        /// it was on, keep their rows and their old version for the next launch.
        public var wasCanceled = false

        public init() {}
    }

    /// Recomputes the style runs of every book whose `styleVersion` is older than
    /// `currentStyleVersion` from its kept source (`source.<ext>`), one book and one
    /// chapter at a time, and stores them with the current version
    /// (`BookCatalog.restyle`). Called by the facade after launch, at background priority
    /// and only while the app is in the foreground
    /// (`NovelHereServices.restyleBooksInBackground`).
    ///
    /// - A chapter takes the new runs only when the source's conversion of it has the
    ///   stored text hash now; a chapter whose text differs, or that the source no longer
    ///   converts (damaged, refused), keeps its runs, which point into its stored text, and
    ///   the rest of the book is restyled. Heading runs stay the stored ones: listening's
    ///   title sentences come from them (`PreparedChapter.titleSentences`), which
    ///   `BookTextSource` keeps until a `.bookReplaced`, and the scheduler and the
    ///   coordinator must skip the same sentences.
    /// - TXT has none of the book's formatting (its runs are the headings its chapter rules
    ///   found, and the stored source alone does not give those rules): a TXT book only
    ///   takes the current version.
    /// - Each book's rows change in one transaction, guarded by its old version, so a
    ///   re-import or a delete that came in meanwhile wins and nothing is written. Then the
    ///   library drops what it holds of the book, so the reader's next chapter comes with
    ///   the new runs (`displayChapter` reads the row); what the reader already holds stays
    ///   as it is. The reader keeps its layouts by text and runs (`ChapterText.LayoutKey`),
    ///   so a chapter it reads again is laid out again, never paired with old pages.
    /// - A book whose source cannot be read or converted gets a `.storage(.readFailed)` line
    ///   in `diagnostics` whose code is an `errno` (`diagnosticCode(for:)`; ENOENT for a
    ///   missing source). When no later launch of this build can do better (the source is
    ///   missing, or is no longer a book this build reads: `isLasting`), the book takes the
    ///   current version with its rows as they were, so it is neither converted nor logged
    ///   again until the version is raised. When the source could not be read now (an I/O
    ///   error), the book keeps its old version and is tried again at the next launch. A
    ///   failed write is a `.writeFailed` line, and the book is tried again too. No book
    ///   text is logged.
    /// - Runs off the actor, a yield after every chapter; only each book's commit runs on
    ///   the actor, without suspending, so chapter requests from the reader and playback are
    ///   answered meanwhile. Canceling the calling task stops it before the next chapter.
    ///
    /// - Parameter preferred: books to restyle first, in this order (those read most
    ///   recently); the others follow, most recently imported first.
    @concurrent
    public nonisolated func restyleBooks(
        preferring preferred: [String] = [], diagnostics: any DiagnosticsSink
    ) async -> RestyleSummary {
        var summary = RestyleSummary()
        let listed: [String]
        do {
            listed = try catalog.bookIDs(styledBefore: Self.currentStyleVersion)
        } catch {
            diagnostics.record(.storage(StorageDiagnostic(.readFailed)))
            return summary
        }
        let rank = Dictionary(preferred.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let stale = listed.enumerated()
            .sorted { (rank[$0.element] ?? Int.max, $0.offset) < (rank[$1.element] ?? Int.max, $1.offset) }
            .map(\.element)
        for bookID in stale {
            guard !Task.isCancelled else {
                summary.wasCanceled = true
                break
            }
            switch await restyle(bookID: bookID) {
            case .restyled(let chapters, let kept):
                summary.books += 1
                summary.chapters += chapters
                summary.keptChapters += kept
            case .superseded:
                break
            case .failed(let event):
                diagnostics.record(event)
                summary.failedBooks += 1
            case .canceled:
                summary.wasCanceled = true
            }
            if summary.wasCanceled { break }
        }
        return summary
    }

    /// What became of one book.
    enum BookRestyle: Equatable {
        case restyled(chapters: Int, kept: Int)
        /// The book changed meanwhile (re-imported, restyled by another run, deleted):
        /// nothing written.
        case superseded
        /// The source could not be read or converted, or the write failed; the event is for
        /// the diagnostics log. The book keeps its rows, and its old version unless the
        /// failure is lasting (`sourceFailed`).
        case failed(DiagnosticEvent)
        case canceled
    }

    /// Restyles one book, if its row still has an older version: the list was read when the
    /// run began.
    @concurrent
    nonisolated func restyle(bookID: String) async -> BookRestyle {
        let book: BookRecord
        do {
            guard let current = try catalog.book(id: bookID), current.styleVersion < Self.currentStyleVersion else {
                return .superseded
            }
            book = current
        } catch {
            return .failed(.storage(StorageDiagnostic(.readFailed)))
        }
        guard book.format != .txt, !usedRecognition(for: book) else {
            return await commitRestyle(of: book, chapters: [], kept: 0)
        }
        guard BookFiles.isPlainName(book.id), BookFiles.isPlainName(book.sourceFileName) else {
            return await sourceFailed(book, code: Int(ENOENT))
        }
        let url = layout.directory(ofBook: book.id).appendingPathComponent(book.sourceFileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return await sourceFailed(book, code: Int(ENOENT))
        }
        let source: OpenedSource
        do {
            // The rules imports use, so text the importer cuts by them (RTF, HTML, Markdown)
            // is cut into the same chapters again.
            source = try OpenedSource.open(
                url, as: book.format, title: nil, txtEncoding: book.sourceEncoding.flatMap(TextEncodings.encoding(ianaName:)),
                chapterRules: BookImportOptions().chapterRules, offerRecognition: false)
        } catch BookImportFailure.canceled {
            // A PDF's pass over its pages stops when the task is canceled.
            return .canceled
        } catch {
            return await sourceFailed(book, code: Self.diagnosticCode(for: error))
        }
        let stored: [ChapterRecord]
        do {
            stored = try catalog.chapters(bookID: book.id)
        } catch {
            return .failed(.storage(StorageDiagnostic(.readFailed)))
        }
        var changes: [ChapterRestyle] = []
        var kept = 0
        for record in stored {
            guard !Task.isCancelled else { return .canceled }
            guard record.index >= 0, record.index < source.book.chapterCount else {
                kept += 1
                continue
            }
            let content: ChapterContent
            do {
                content = try source.book.chapter(at: record.index)
            } catch {
                let failure = OpenedSource.failure(for: error)
                guard failure != .canceled else { return .canceled }
                let code = Self.diagnosticCode(for: failure)
                // A chapter this build no longer converts keeps its runs, like one whose
                // text changed; a read that failed now leaves the book for the next launch.
                guard Self.isLasting(code) else { return .failed(Self.sourceFailure(code: code)) }
                kept += 1
                continue
            }
            if StableHash.sha256Hex(content.text) == record.textHash {
                let runs = Self.restyledRuns(stored: record.styleRuns, converted: content.styleRuns, text: content.text)
                if runs != record.styleRuns {
                    changes.append(ChapterRestyle(index: record.index, textHash: record.textHash, styleRuns: runs))
                }
            } else {
                kept += 1
            }
            await Task.yield()
        }
        guard !Task.isCancelled else { return .canceled }
        return await commitRestyle(of: book, chapters: changes, kept: kept)
    }

    /// Writes one book's new runs and version, then drops what the library holds of it, on
    /// the actor and without suspending, so that no chapter request sees the new rows and
    /// then a prepared chapter made from the old ones.
    func commitRestyle(of book: BookRecord, chapters: [ChapterRestyle], kept: Int) -> BookRestyle {
        let restyled: Int?
        do {
            restyled = try catalog.restyle(
                bookID: book.id, from: book.styleVersion, to: Self.currentStyleVersion, chapters: chapters)
        } catch {
            return .failed(.storage(StorageDiagnostic(.writeFailed)))
        }
        guard let restyled else { return .superseded }
        if restyled > 0 { dropCaches(ofBook: book.id) }
        // A chapter whose hash changed between the read and the write kept its runs.
        return .restyled(chapters: restyled, kept: kept + chapters.count - restyled)
    }

    /// A book whose source could not be opened: logged, and when no later launch of this
    /// build can open it (`isLasting`), brought to the current version with its rows as they
    /// were, so that it is not converted and logged again at every launch.
    func sourceFailed(_ book: BookRecord, code: Int) -> BookRestyle {
        let failure = Self.sourceFailure(code: code)
        guard Self.isLasting(code) else { return .failed(failure) }
        switch commitRestyle(of: book, chapters: [], kept: 0) {
        case .restyled: return .failed(failure)
        case let other: return other
        }
    }

    /// A source failure no later launch of this build can mend: the source is missing
    /// (ENOENT; only a re-import, which stores a new one, brings it back) or is no longer a
    /// book this build reads (EFTYPE: damaged, refused, of no known format). A version
    /// raised for new importers tries such a book again. Anything else (EIO, a file-system
    /// code) may pass, and the book is tried again at the next launch.
    static func isLasting(_ code: Int) -> Bool {
        code == Int(ENOENT) || code == Int(EFTYPE)
    }

    /// The runs a restyled chapter stores: the conversion's, with the stored chapter's
    /// headings in place of the conversion's when the two differ (see `restyleBooks`).
    static func restyledRuns(
        stored: [ChapterContent.StyleRun], converted: [ChapterContent.StyleRun], text: String
    ) -> [ChapterContent.StyleRun] {
        let storedHeadings = stored.filter(\.kind.marksHeading)
        guard converted.filter(\.kind.marksHeading) != storedHeadings else { return converted }
        return ChapterContent.StyleRun.stored(storedHeadings + converted.filter { !$0.kind.marksHeading }, in: text)
    }

    static func sourceFailure(code: Int) -> DiagnosticEvent {
        .storage(StorageDiagnostic(.readFailed, code: code))
    }

    /// The `errno` the log gives a source that could not be opened or converted: EFTYPE for
    /// one that is no longer a book this build reads (damaged, refused, of no known
    /// format), EIO when it could not be read, the code itself for a file-system error.
    static func diagnosticCode(for failure: BookImportFailure) -> Int {
        switch failure {
        case .unsupportedFormat, .drmProtected, .passwordProtected, .corrupt, .encodingUndetermined, .noText, .scannedPDF, .recognitionFailed,
            .tooLarge, .tooLong:
            Int(EFTYPE)
        case .fileSystem(let code): code
        case .canceled: Int(ECANCELED)
        case .unreadable, .storage, .unknownBook: Int(EIO)
        }
    }
}

extension ChapterContent.StyleRun.Kind {
    fileprivate var marksHeading: Bool {
        if case .heading = self { true } else { false }
    }
}
