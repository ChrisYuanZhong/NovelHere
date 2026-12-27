import CoreModel
import Foundation
import PDFKit
import Synchronization

/// A PDF read as reflowed text (decision 71): each page's lines joined again into
/// paragraphs, running heads, footers and page numbers dropped, hyphenation undone,
/// headings, emphasis, colors and sizes kept as formatting runs (decision 70), chapters
/// from the outline (bookmarks) or, without one, from TXT's chapter rules. Tables, figures
/// and page layout are lost. The optional OCR initializer recognizes scanned pages;
/// ordinary imports leave them empty (`textlessPageRatio`).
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
    /// A file of more pages is refused as `.tooLong` (the longest books have a few thousand).
    public static let maxPages = 10_000
    /// Text (UTF-16 units) and lines past which the pages are refused as `.tooLong`:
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
    /// `maxPages`, `maxCharacters` and `maxLines`; smaller in tests.
    struct Limits: Sendable {
        var pages = PDFBook.maxPages
        var characters = PDFBook.maxCharacters
        var lines = PDFBook.maxLines
    }

    private let ocr: PDFOCRSettings?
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
    ///   as Adobe's ADEPT), `.malformed` (a PDF PDFKit cannot open, or one without pages),
    ///   `.tooLong` (more than `maxPages` pages: refused rather than cut short).
    public convenience init(url: URL) throws {
        try self.init(url: url, limits: Limits())
    }

    /// Recognizes textless pages once, checkpointing each page before continuing.
    /// The caller owns the private directory and removes it after publication or cancellation.
    public convenience init(url: URL, ocr: PDFOCRSettings) throws {
        try self.init(url: url, limits: Limits(), ocr: ocr)
        _ = try analyzed()
    }

    init(url: URL, limits: Limits, ocr: PDFOCRSettings? = nil) throws {
        self.ocr = ocr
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
        guard document.pageCount <= limits.pages else { throw BookImportError.tooLong }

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

    /// Recognizes a representative interior page and persists it for the eventual import.
    public static func preview(url: URL, ocr: PDFOCRSettings, pageIndex: Int? = nil) throws -> PDFOCRPreview {
        let book = try PDFBook(url: url, limits: Limits())
        let index = pageIndex ?? ocr.previewIndex(pageCount: book.pageCount)
        guard (0..<book.pageCount).contains(index) else { throw PDFOCRError.page(index) }
        let checkpoint = try PDFOCRCheckpoint(settings: ocr, pageCount: book.pageCount)
        return try book.document.withLock { document in
            try Task.checkCancellation()
            guard let page = document.page(at: index) else { throw PDFOCRError.page(index) }
            let image = try PDFOCRReader.image(of: page, index: index)
            let text: PDFPageText
            if let saved = try checkpoint.page(at: index) {
                text = saved
            } else {
                let native = PDFPageReader.read(page, index: index)
                text = ocr.needsRecognition(native) ? try PDFOCRReader.read(page, index: index, settings: ocr, image: image) : native
                try Task.checkCancellation()
                try checkpoint.save(text)
            }
            try Task.checkCancellation()
            return PDFOCRPreview(image: image, text: text.lines.map(\.text).joined(separator: "\n"), pageIndex: index, pageCount: book.pageCount)
        }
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

    /// Automatic destinations in the stored coordinates of a bookmarked PDF.
    public var linkedContents: [TOCEntry]? { (try? analyzed())?.linkedContents }

    /// The selected destinations came from the PDF outline.
    public var usesBookmarks: Bool { (try? analyzed())?.usesBookmarks ?? false }

    /// Reuse the exact scan decision after stripping recurring headers, footers and numbers.
    public var textlessPages: IndexSet { (try? analyzed())?.textlessPages ?? [] }

    /// The share of the pages read (0...1) with no text once running heads, footers and
    /// page numbers are dropped: near 1 for a scanned book, which has pictures of pages and
    /// no text.
    public var textlessPageRatio: Double {
        (try? analyzed())?.textlessPageRatio ?? 0
    }

    /// - Throws: `BookImportError.chapterOutOfRange`, `.tooLong` (more text than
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
                var pages = try readPages()
                if ocr != nil { try PDFOCRReader.normalizeBody(in: &pages) }
                let analyzed = try PDFAnalysis.analyze(pages: pages, outline: outline)
                try Task.checkCancellation()
                state = .done(analyzed)
                return analyzed
            } catch let error as BookImportError {
                state = .failed(error)
                throw error
            }
        }
    }

    /// The async import can use Vision's document request. Keep at most one
    /// candidate bitmap alive, and checkpoint the final reading order.
    public static func recognizing(url: URL, ocr: PDFOCRSettings) async throws -> PDFBook {
        guard #available(iOS 26, macOS 26, *) else { return try PDFBook(url: url, ocr: ocr) }
        let book = try PDFBook(url: url, limits: Limits(), ocr: ocr)
        let checkpoint = try PDFOCRCheckpoint(settings: ocr, pageCount: book.pageCount)
        var pages: [PDFPageText] = []
        var characters = 0, lines = 0
        while pages.count < book.pageCount {
            var image: CGImage?
            var batch = try book.readBatch(start: pages.count, checkpoint: checkpoint,
                                           characters: &characters, lines: &lines) { image = $0 }
            if let image, let last = batch.indices.last {
                let originalCount = batch[last].lines.reduce(0) { $0 + $1.text.utf16.count }
                batch[last] = await OCRTable.read(batch[last], image: image, language: ocr.language)
                try Task.checkCancellation()
                characters += batch[last].lines.reduce(0) { $0 + $1.text.utf16.count } - originalCount
                guard characters <= book.limits.characters else { throw BookImportError.tooLong }
                try checkpoint.save(batch[last])
                ocr.progress(batch[last].index + 1, book.pageCount)
            }
            pages += batch
        }
        try PDFOCRReader.normalizeBody(in: &pages)
        let result = try PDFAnalysis.analyze(pages: pages, outline: book.outline)
        try Task.checkCancellation()
        book.contents.withLock { $0 = .done(result) }
        return book
    }

    private func readPages() throws -> [PDFPageText] {
        let checkpoint = try ocr.map { try PDFOCRCheckpoint(settings: $0, pageCount: pageCount) }
        var pages: [PDFPageText] = []
        var characters = 0, lines = 0
        while pages.count < pageCount {
            let batch = try readBatch(start: pages.count, checkpoint: checkpoint, characters: &characters, lines: &lines)
            pages += batch
        }
        return pages
    }

    private func readBatch(start: Int, checkpoint: PDFOCRCheckpoint?, characters: inout Int, lines: inout Int,
                           tableImage: ((CGImage) -> Void)? = nil) throws -> [PDFPageText] {
        let count = pageCount
        // Pages read through this document: up to `pagesPerDocument`, fewer once it has
        // given out `charactersPerDocument`.
        // A document that no longer opens, or a page it does not return, would lose text:
        // the import fails with the reason instead of going on with pages left blank.
        return try autoreleasepool { () throws -> [PDFPageText] in
            var opened: PDFDocument?
            var batch: [PDFPageText] = []
            var batchCharacters = 0
            // Native pages share a document. End the batch immediately after a
            // scan so PDFKit releases its decoded image before the next scan.
            for index in start..<min(start + Self.pagesPerDocument, count) {
                try Task.checkCancellation()
                var pending: CGImage?
                // PDFKit's text objects are autoreleased: drained page by page.
                let page = try autoreleasepool { () throws -> PDFPageText in
                    if let saved = try checkpoint?.page(at: index) { return saved }
                    if opened == nil { opened = Self.openDocument(data) }
                    guard let document = opened, !document.isLocked else {
                        throw BookImportError.malformed("PDF could not be opened again at page \(index + 1)")
                    }
                    guard let page = document.page(at: index) else {
                        throw BookImportError.malformed("page \(index + 1) unreadable")
                    }
                    var text = PDFPageReader.read(page, index: index)
                    if let ocr, ocr.needsRecognition(text) {
                        text = try PDFOCRReader.read(page, index: index, settings: ocr) { pending = $0 }
                    }
                    try Task.checkCancellation()
                    if let pending, let tableImage { tableImage(pending) }
                    else { try checkpoint?.save(text) }
                    return text
                }
                let pageCharacters = page.lines.reduce(0) { $0 + $1.text.utf16.count }
                characters += pageCharacters
                lines += page.lines.count
                guard characters <= limits.characters, lines <= limits.lines else {
                    throw BookImportError.tooLong
                }
                if pending == nil || tableImage == nil { ocr?.progress(index + 1, count) }
                batch.append(page)
                batchCharacters += pageCharacters
                if page.recognized || batchCharacters >= Self.charactersPerDocument { break }
            }
            return batch
        }
    }
}
