import CoreModel
import DOCXImport
import EPUBImport
import FB2Import
import Foundation
import ListeningContracts
import MOBIImport
import PDFImport
import RichTextImport
import TXTImport

/// A source file opened by its format's importer, ready to be converted chapter by chapter
/// (`BookStaging`). Made by `BookLibrary.importBook`, `.reimport` and `.restyleBooks`, off
/// the actor.
struct OpenedSource: Sendable {
    let book: any BookSource
    let format: BookFormat
    /// The book's own metadata, with the title the caller asked for.
    let metadata: BookMetadata
    /// TXT: the IANA name of the encoding the file was decoded with; Markdown: of the one the
    /// user picked, if they did (so a re-import and the reader's pictures decode it alike).
    var sourceEncoding: String?
    /// TXT: how the encoding was decided and whether bytes were replaced.
    let txtDecoding: TXTDecoding?
    var recognized = false

    /// - Parameters:
    ///   - title: replaces the book's own title (the book's metadata, the file name); nil
    ///     keeps it.
    ///   - txtEncoding: the encoding the user picked for a TXT (`TXTBook.Options`) or
    ///     Markdown file; nil detects one. Other formats ignore it.
    ///   - chapterRules: the heading rules for text that marks no chapters itself: TXT,
    ///     RTF, HTML and Markdown.
    static func open(
        _ url: URL, as format: BookFormat, title: String?, txtEncoding: String.Encoding?, chapterRules: [ChapterRule],
        ocr: PDFOCRSettings? = nil
    ) throws(BookImportFailure) -> OpenedSource {
        switch format {
        case .epub:
            let book: EPUBBook
            do {
                book = try EPUBBook(url: url)
            } catch {
                throw refusal(error, of: url, as: .epub)
            }
            return OpenedSource(book: book, format: .epub, title: title)
        case .mobi, .azw3:
            let book: MOBIBook
            do {
                book = try MOBIBook(url: url)
            } catch {
                throw refusal(error, of: url, as: format)
            }
            // A combined file is read for its KF8 half and counts as AZW3 (`BookFormat`).
            return OpenedSource(book: book, format: book.isKF8 ? .azw3 : .mobi, title: title)
        case .pdf:
            let book: PDFBook
            do {
                if let ocr {
                    book = try PDFBook(url: url, ocr: ocr)
                    try Task.checkCancellation()
                    var source = OpenedSource(book: book, format: .pdf, title: title)
                    source.recognized = true
                    return source
                }
                book = try PDFBook(url: url)
            } catch PDFOCRError.page(let index) {
                throw .recognitionFailed(page: index + 1)
            } catch PDFOCRError.storage {
                throw .storage
            } catch {
                throw refusal(error, of: url, as: .pdf)
            }
            // Initial pass before offering recognition. Reading every page happens here, once; the
            // book keeps what it found for the chapters. A canceled task stops the pass,
            // which then finds no page without text: canceled, not a PDF of text.
            let textlessPageRatio = book.textlessPageRatio
            try BookLibrary.checkCancellation()
            if textlessPageRatio >= scannedPDFRatio { throw .scannedPDF(pages: book.textlessPages) }
            return OpenedSource(book: book, format: .pdf, title: title)
        case .fb2:
            let book: FB2Book
            do {
                book = try FB2Book(url: url)
            } catch {
                throw refusal(error, of: url, as: .fb2)
            }
            return OpenedSource(book: book, format: .fb2, title: title)
        case .docx:
            let book: DOCXBook
            do {
                book = try DOCXBook(url: url)
            } catch BookImportError.unsupportedFormat where isCompoundFile(url) {
                // An old binary Word file (or another Office file of that kind) is a format
                // NovelHere does not open, whatever its name says (PLAN 4.9): not damaged.
                throw .unsupportedFormat
            } catch {
                throw refusal(error, of: url, as: .docx)
            }
            return OpenedSource(book: book, format: .docx, title: title)
        case .rtf:
            let book: RTFBook
            do {
                book = try RTFBook(url: url, chapterRules: chapterRules)
            } catch {
                throw refusal(error, of: url, as: .rtf)
            }
            return OpenedSource(book: book, format: .rtf, title: title)
        case .html:
            let book: HTMLBook
            do {
                book = try HTMLBook(url: url, chapterRules: chapterRules)
            } catch {
                throw refusal(error, of: url, as: .html)
            }
            return OpenedSource(book: book, format: .html, title: title)
        case .markdown:
            let book: MarkdownBook
            do {
                book = try MarkdownBook(url: url, chapterRules: chapterRules, encoding: txtEncoding)
            } catch {
                throw refusal(error, of: url, as: .markdown)
            }
            var source = OpenedSource(book: book, format: .markdown, title: title)
            source.sourceEncoding = txtEncoding.flatMap(TextEncodings.ianaName(of:))
            return source
        case .txt:
            let book: TXTBook
            do {
                book = try TXTBook(url: url, options: TXTBook.Options(encoding: txtEncoding, title: title, rules: chapterRules))
            } catch {
                throw refusal(error, of: url, as: .txt)
            }
            return OpenedSource(
                book: book, format: .txt, metadata: book.metadata,
                sourceEncoding: TextEncodings.ianaName(of: book.encoding),
                txtDecoding: TXTDecoding(detection: book.encodingDetection, hadInvalidBytes: book.hadInvalidBytes))
        }
    }

    /// A PDF with at least this share of pages without text is pictures of pages (a scan),
    /// which needs recognition (§4.8.1).
    static let scannedPDFRatio = 0.9

    /// The failure an importer's refusal of `url` stands for (`failure(for:)`): a document
    /// without a line of text (`BookImportError.noText`) is `.noText`, and a file of another
    /// kind is damaged when its name says it is of this one (a ZIP that is no EPUB, named
    /// `.epub`), of another kind otherwise.
    ///
    /// The importers tell a password (PDF, Word: `.passwordProtected`) from DRM themselves.
    static func refusal(_ error: any Error, of url: URL, as format: BookFormat) -> BookImportFailure {
        let failure = failure(for: error)
        switch failure {
        case .unsupportedFormat where SourceInspection.isNamed(url, as: format):
            return .corrupt
        default:
            return failure
        }
    }

    /// The file starts as an OLE compound file does: an old binary Office file, which
    /// `SourceInspection` hands to the Word importer.
    private static func isCompoundFile(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return DOCXBook.isCompoundFile(head: (try? handle.read(upToCount: 8)) ?? Data())
    }

    /// The failure an importer's error stands for: a `CancellationError` (PDF stops its
    /// pass over the pages when the task is canceled) is `.canceled`; any other error that
    /// is not an import error is taken for a broken file.
    static func failure(for error: any Error) -> BookImportFailure {
        if error is CancellationError { return .canceled }
        return (error as? BookImportError).map(BookImportFailure.init) ?? .corrupt
    }
}

extension OpenedSource {
    /// A book other than TXT, with the title the caller asked for in place of its own. (In
    /// an extension, so the memberwise initializer stays.)
    fileprivate init(book: any BookSource, format: BookFormat, title: String?) {
        var metadata = book.metadata
        if let title { metadata.title = title }
        self.init(book: book, format: format, metadata: metadata, sourceEncoding: nil, txtDecoding: nil)
    }
}
