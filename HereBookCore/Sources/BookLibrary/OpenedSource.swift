import CoreModel
import EPUBImport
import Foundation
import ListeningContracts
import TXTImport

/// A source file opened by its format's importer, ready to be converted chapter by chapter
/// (`BookStaging`). Made by `BookLibrary.importBook` and `.reimport`, off the actor.
struct OpenedSource: Sendable {
    let book: any BookSource
    let format: BookFormat
    /// The book's own metadata, with the title the caller asked for.
    let metadata: BookMetadata
    /// TXT: the IANA name of the encoding the file was decoded with.
    let sourceEncoding: String?
    /// TXT: how the encoding was decided and whether bytes were replaced.
    let txtDecoding: TXTDecoding?

    /// - Parameters:
    ///   - title: replaces the book's own title (EPUB metadata, the TXT file name); nil
    ///     keeps it.
    ///   - txtEncoding, chapterRules: TXT only (`TXTBook.Options`).
    static func open(
        _ url: URL, as format: BookFormat, title: String?, txtEncoding: String.Encoding?, chapterRules: [ChapterRule]
    ) throws(BookImportFailure) -> OpenedSource {
        switch format {
        case .epub:
            let book: EPUBBook
            do {
                book = try EPUBBook(url: url)
            } catch {
                // A ZIP that is no EPUB (no container, or an archive cut short): damaged
                // when its name says EPUB, of another kind otherwise.
                let failure = failure(for: error)
                throw failure == .unsupportedFormat && SourceInspection.isNamedEPUB(url) ? .corrupt : failure
            }
            var metadata = book.metadata
            if let title { metadata.title = title }
            return OpenedSource(book: book, format: .epub, metadata: metadata, sourceEncoding: nil, txtDecoding: nil)
        case .mobi, .azw3, .pdf, .fb2, .docx, .rtf, .html, .markdown:
            // Wired once their importers are in (decisions 70-72).
            throw .unsupportedFormat
        case .txt:
            let book: TXTBook
            do {
                book = try TXTBook(url: url, options: TXTBook.Options(encoding: txtEncoding, title: title, rules: chapterRules))
            } catch BookImportError.malformed {
                // The one malformed file TXTBook knows: one without a line of text.
                throw .noText
            } catch {
                throw failure(for: error)
            }
            return OpenedSource(
                book: book, format: .txt, metadata: book.metadata,
                sourceEncoding: TextEncodings.ianaName(of: book.encoding),
                txtDecoding: TXTDecoding(detection: book.encodingDetection, hadInvalidBytes: book.hadInvalidBytes))
        }
    }

    /// The failure an importer's error stands for; an error that is not an import error
    /// (none is thrown today) is taken for a broken file.
    static func failure(for error: any Error) -> BookImportFailure {
        (error as? BookImportError).map(BookImportFailure.init) ?? .corrupt
    }
}
