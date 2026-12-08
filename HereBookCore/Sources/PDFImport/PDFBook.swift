import CoreModel
import Foundation
import PDFKit
import Synchronization

/// A PDF read as reflowed text (decision 71): each page's lines joined again into
/// paragraphs, running heads, footers and page numbers dropped, hyphenation undone,
/// headings, emphasis, colors and sizes kept as formatting runs (decision 70), chapters
/// from the outline (bookmarks) or, without one, from TXT's chapter rules. Tables, figures
/// and page layout are lost; there is no OCR, so a scanned PDF has no text
/// (`textlessPageRatio`).
///
/// Opening reads the header, the document information and the outline only. The pages are
/// read once, in order, the first time the chapters are asked for (`chapterCount`, `toc`,
/// `chapter(at:)` or `textlessPageRatio`): running heads are found by comparing pages, and
/// the book's body size by looking at all of them. That pass is the cost of an import
/// (about 7.5 ms a page on a Mac) and stops early when the task is canceled, reading and
/// joining alike (`chapter(at:)` then throws `CancellationError`, and nothing is kept, so a
/// later call starts again); the chapters are then built from what it kept, without
/// PDFKit. Safe to use from any thread. A file whose pages hold more text than any book
/// (`maxCharacters`, `maxLines`: a small file can repeat one dense page thousands of
/// times) is refused once the pass reaches that much, before it holds gigabytes.
///
/// The file is memory-mapped (as `TXTBook` maps its file) and the pass reads it through a
/// fresh `PDFDocument` every `pagesPerDocument` pages, or sooner once a document has given
/// out `charactersPerDocument` of text: a document keeps caches for every page whose text it
/// gave out until the document itself goes, about 0.3 MB for a page of a novel (measured on
/// the 500-page test book: +153 MB through one document, +35 MB with a document per 64
/// pages, at the same speed) and far more for a dense one.
public final class PDFBook: BookSource {
    /// The name `resource(named:)` serves the cover under: the first page as a PNG.
    public static let coverResourceName = "cover.png"
    /// The cover's long side, in pixels.
    public static let coverMaxPixels = 1_024
    /// Pages after this many are not read (a malicious or broken file): see `isTruncated`.
    public static let maxPages = 10_000
    /// Text (UTF-16 units) and lines past which the pages are refused as `.malformed`:
    /// several times the longest books (a 2,000-page novel has about 4 million characters
    /// and 80,000 lines).
    public static let maxCharacters = 50_000_000
    public static let maxLines = 1_000_000
    /// The pass reads at most this many pages, and about this much text, through one
    /// `PDFDocument`.
    static let pagesPerDocument = 64
    static let charactersPerDocument = 500_000

    public let metadata: BookMetadata
    /// Pages in the file.
    public let pageCount: Int
    /// The file has more pages than are read (`maxPages`): the book ends early, and
    /// bookmarks to the pages left out are left out too.
    public var isTruncated: Bool { pageCount > limits.pages }

    /// `maxPages`, `maxCharacters` and `maxLines`; smaller in tests.
    struct Limits: Sendable {
        var pages = PDFBook.maxPages
        var characters = PDFBook.maxCharacters
        var lines = PDFBook.maxLines
    }

    private let limits: Limits

    /// The file's bytes, mapped.
    private let data: Data
    /// For the cover; the pages' text is read through documents of their own.
    private let document: Mutex<PDFDocument>
    private let outline: [OutlineEntry]
    private let contents = Mutex<Pass>(.notRun)

    /// Where the one pass over the pages stands.
    private enum Pass {
        case notRun
        case done(PDFContents)
        case failed(BookImportError)
    }

    /// - Throws: `BookImportError.unreadable` (the file cannot be read), `.unsupportedFormat`
    ///   (no PDF header), `.passwordProtected` (a password is needed to open it; restrictions
    ///   set by an owner password, such as no copying, do not stop reading), `.drmProtected`
    ///   (encrypted under a security handler other than the standard one: a DRM scheme such
    ///   as Adobe's ADEPT), `.malformed` (a PDF PDFKit cannot open, or one without pages).
    public convenience init(url: URL) throws {
        try self.init(url: url, limits: Limits())
    }

    init(url: URL, limits: Limits) throws {
        self.limits = limits
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw BookImportError.unreadable
        }
        guard PDFFileFacts.looksLikePDF(data.prefix(1_024)) else { throw BookImportError.unsupportedFormat }
        // PDFKit opens only the standard handler's files. One under another handler it reads
        // as if it were not encrypted ("unsupported security handler"), pages it cannot
        // decode and all, so the file's own encryption dictionary decides.
        if let handler = PDFFileFacts.securityHandler(data), handler != PDFFileFacts.standardSecurityHandler {
            throw BookImportError.drmProtected
        }
        guard let document = Self.openDocument(data) else {
            throw PDFFileFacts.mentionsEncryption(data)
                ? BookImportError.passwordProtected : BookImportError.malformed("unparseable PDF")
        }
        if document.isLocked {
            throw BookImportError.passwordProtected
        }
        guard document.pageCount > 0 else { throw BookImportError.malformed("no pages") }

        let attributes = document.documentAttributes ?? [:]
        func attribute(_ key: PDFDocumentAttribute) -> Any? {
            attributes[AnyHashable(key.rawValue)] ?? attributes[AnyHashable(key)]
        }
        metadata = BookMetadata(
            title: PDFFileFacts.title(attribute(.titleAttribute) as? String) ?? url.deletingPathExtension().lastPathComponent,
            author: PDFFileFacts.author(attribute(.authorAttribute)),
            coverResource: Self.coverResourceName)
        pageCount = document.pageCount
        outline = OutlineReader.entries(of: document)
        self.data = data
        self.document = Mutex(document)
    }

    /// The document, unlocked with the empty password if it has one (a file that only
    /// restricts copying or printing opens that way); nil when PDFKit cannot read it.
    private static func openDocument(_ data: Data) -> PDFDocument? {
        guard let document = PDFDocument(data: data) else { return nil }
        if document.isLocked { _ = document.unlock(withPassword: "") }
        return document
    }

    /// "%PDF-" within the first 1,024 bytes: how the library tells a PDF by its content.
    public static func looksLikePDF(_ head: Data) -> Bool {
        PDFFileFacts.looksLikePDF(head)
    }

    // MARK: BookSource

    /// At least 1: a PDF without text has one empty chapter, and the library reports that it
    /// has no text. 1 as well when the pass was canceled or refused the pages:
    /// `chapter(at:)` then throws.
    public var chapterCount: Int {
        (try? analyzed())?.chapters.count ?? 1
    }

    /// With an outline, its bookmarks (`level` from their depth, offsets where their
    /// targets are in the text); without one, as a TXT book's: one entry per heading and
    /// one untitled entry per untitled part.
    public var toc: [TOCEntry] {
        (try? analyzed())?.toc ?? []
    }

    /// The share of the pages read (0...1) with no text once running heads, footers and
    /// page numbers are dropped: near 1 for a scanned book, which has pictures of pages and
    /// no text.
    public var textlessPageRatio: Double {
        (try? analyzed())?.textlessPageRatio ?? 0
    }

    /// - Throws: `BookImportError.chapterOutOfRange`, `.malformed` (more text than
    ///   `maxCharacters` or `maxLines`), or `CancellationError` when the task was canceled
    ///   during the pass.
    public func chapter(at index: Int) throws -> ChapterContent {
        try analyzed().chapter(at: index)
    }

    /// The cover (`coverResourceName`): the first page drawn as a PNG. A PDF has no other
    /// resources in this version.
    public func resource(named name: String) throws -> Data {
        guard name == Self.coverResourceName else { throw BookImportError.resourceNotFound(name) }
        let png = document.withLock { document -> Data? in
            guard let page = document.page(at: 0)?.pageRef else { return nil }
            return CoverRenderer.png(of: page, maxPixels: Self.coverMaxPixels)
        }
        guard let png else { throw BookImportError.resourceNotFound(name) }
        return png
    }

    // MARK: Reading the pages

    /// The chapters, worked out on first use.
    /// - Throws: `CancellationError` when the task was canceled during the pass (nothing is
    ///   kept then, so a later call starts again), or the `BookImportError` that refused
    ///   the pages (kept: every later call throws it too).
    private func analyzed() throws -> PDFContents {
        try contents.withLock { state throws -> PDFContents in
            switch state {
            case .done(let contents): return contents
            case .failed(let error): throw error
            case .notRun: break
            }
            do {
                let pages = try readPages()
                let analyzed = try PDFAnalysis.analyze(pages: pages, outline: outline)
                state = .done(analyzed)
                return analyzed
            } catch let error as BookImportError {
                state = .failed(error)
                throw error
            }
        }
    }

    /// Every page's lines, up to `maxPages`.
    /// - Throws: `CancellationError`, or `BookImportError.malformed` past `maxCharacters`
    ///   or `maxLines`, or when a batch's document does not open again or a page is not
    ///   returned.
    private func readPages() throws -> [PDFPageText] {
        let count = min(pageCount, limits.pages)
        var pages: [PDFPageText] = []
        pages.reserveCapacity(count)
        var characters = 0
        var lines = 0
        var start = 0
        while start < count {
            // Pages read through this document: up to `pagesPerDocument`, fewer once it has
            // given out `charactersPerDocument`.
            // A document that no longer opens, or a page it does not return, would lose text:
            // the import fails with the reason instead of going on with pages left blank.
            let read = try autoreleasepool { () throws -> [PDFPageText] in
                guard let document = Self.openDocument(data), !document.isLocked else {
                    throw BookImportError.malformed("PDF could not be opened again at page \(start + 1)")
                }
                var batch: [PDFPageText] = []
                var batchCharacters = 0
                for index in start..<min(start + Self.pagesPerDocument, count) {
                    try Task.checkCancellation()
                    // PDFKit's text objects are autoreleased: drained page by page.
                    let page = try autoreleasepool { () throws -> PDFPageText in
                        guard let page = document.page(at: index) else {
                            throw BookImportError.malformed("page \(index + 1) unreadable")
                        }
                        return PDFPageReader.read(page, index: index)
                    }
                    let pageCharacters = page.lines.reduce(0) { $0 + $1.text.utf16.count }
                    characters += pageCharacters
                    lines += page.lines.count
                    guard characters <= limits.characters, lines <= limits.lines else {
                        throw BookImportError.malformed("more text than a book holds")
                    }
                    batch.append(page)
                    batchCharacters += pageCharacters
                    if batchCharacters >= Self.charactersPerDocument { break }
                }
                return batch
            }
            pages += read
            start += read.count
        }
        return pages
    }
}
