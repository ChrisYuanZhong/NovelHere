import CoreModel
import FB2Import
import Foundation
import ListeningContracts
import RichTextImport
import TXTImport

/// How to import one file.
public struct BookImportOptions: Sendable {
    var scan: ScanImport?

    /// The largest source file accepted, of any format. An EPUB is read entry by entry from
    /// the file (`EPUBBook`), so its size does not decide the memory an import takes.
    public static let defaultMaxSourceBytes: Int64 = 256 << 20
    /// The largest TXT file accepted. `TXTBook` holds the whole decoded text and its
    /// normalized copy in memory, so the import's peak memory grows with the file: by about
    /// 6.5 times its size for GB18030 (3 for UTF-8), 11 times with chapters of about 100
    /// characters (docs/spikes/txt-import-memory.md, on a Mac). At 64 MB that is at most
    /// about 710 MB; at the 256 MB allowed for any file it would be 1.7 to 2.8 GB
    /// (extrapolated), enough for iOS to end the app on an iPhone with 4 or 6 GB of memory
    /// (the review's estimate). 64 MB is over 20 million Chinese characters in UTF-8. Not
    /// measured on a device.
    public static let defaultMaxTXTBytes: Int64 = 64 << 20

    /// TXT and Markdown: the encoding the user picked, instead of detecting one (PLAN 4.2).
    public var txtEncoding: String.Encoding?
    /// The title to give the book; nil keeps what the file says (EPUB metadata, the TXT
    /// file name).
    public var title: String?
    /// TXT only: the chapter-heading rules (PLAN 4.2, user-editable in M7).
    public var chapterRules: [ChapterRule]
    /// Every file larger than this is `.tooLarge`, whatever its format.
    public var maxSourceBytes: Int64
    /// A TXT file larger than this is `.tooLarge`; the smaller of the two limits applies.
    public var maxTXTBytes: Int64

    public init(
        txtEncoding: String.Encoding? = nil, title: String? = nil, chapterRules: [ChapterRule] = ChapterRule.defaults,
        maxSourceBytes: Int64 = BookImportOptions.defaultMaxSourceBytes,
        maxTXTBytes: Int64 = BookImportOptions.defaultMaxTXTBytes
    ) {
        self.txtEncoding = txtEncoding
        self.title = title
        self.chapterRules = chapterRules
        self.maxSourceBytes = maxSourceBytes
        self.maxTXTBytes = maxTXTBytes
    }

    /// The limit for a file of this format: TXT's own, and for FB2, RTF, HTML and Markdown
    /// the most their importers read (they hold the whole document in memory, several times
    /// its size), so a larger file is `.tooLarge` rather than refused as broken. A zipped
    /// FB2 book is held to its document's limit too: its book entry is no smaller.
    func maxBytes(for format: BookFormat) -> Int64 {
        switch format {
        case .txt: min(maxSourceBytes, maxTXTBytes)
        case .fb2: min(maxSourceBytes, Int64(FB2Book.maxDocumentSize))
        case .rtf: min(maxSourceBytes, Int64(RTFBook.maxFileSize))
        case .html: min(maxSourceBytes, Int64(HTMLBook.maxFileSize))
        case .markdown: min(maxSourceBytes, Int64(MarkdownBook.maxFileSize))
        case .epub, .mobi, .azw3, .pdf, .docx: maxSourceBytes
        }
    }
}

/// How far an import is: for a progress bar and nothing else.
public struct ImportProgress: Sendable, Equatable {
    public enum Stage: Sendable, Equatable {
        /// Copying the source and hashing it (for the duplicate check).
        case reading
        case recognizing(completed: Int, total: Int)
        /// Converting chapters into the internal model.
        case converting
        /// Writing the text file and the rows.
        case writing
        case finished
    }

    public var stage: Stage
    /// Chapters converted so far; 0 before `.converting`.
    public var convertedChapters: Int
    /// Chapters in the book once the source has been opened; nil before.
    public var chapterCount: Int?

    public init(stage: Stage, convertedChapters: Int = 0, chapterCount: Int? = nil) {
        self.stage = stage
        self.convertedChapters = convertedChapters
        self.chapterCount = chapterCount
    }
}

/// What an import produced.
public enum ImportResult: Sendable, Equatable {
    /// A new book. `txtDecoding` says how a TXT file was decoded (nil for an EPUB).
    case imported(BookRecord, txtDecoding: TXTDecoding?)
    /// The file is byte for byte the source of a book already in the library: nothing was
    /// imported, the existing book is returned (its position and audio stay as they are).
    case duplicate(of: BookRecord)

    /// The book either way.
    public var book: BookRecord {
        switch self {
        case .imported(let book, _), .duplicate(let book): book
        }
    }
}

/// How a TXT file's bytes became the book's text (PLAN 4.2: "default GB18030, manual
/// override"). The app offers to import again with another encoding
/// (`BookImportOptions.txtEncoding`, `BookLibrary.reimport`) when the encoding was guessed
/// or bytes were lost, since the stored text is frozen and a wrong decoding stays until then.
public struct TXTDecoding: Sendable, Equatable {
    /// How the encoding was decided. `detection.isGuess` is true when it was inferred from
    /// the bytes (`.heuristic`, or `.fallback` to GB18030), false for a byte-order mark,
    /// valid UTF-8 or the encoding the user picked.
    public var detection: TXTEncodingDetection
    /// Some bytes were not valid in the encoding and became U+FFFD.
    public var hadInvalidBytes: Bool

    public init(detection: TXTEncodingDetection, hadInvalidBytes: Bool) {
        self.detection = detection
        self.hadInvalidBytes = hadInvalidBytes
    }
}

/// Why an import failed. Typed reasons only: the app localizes them (no user-visible
/// strings in the package). After every failure the library is as it was before the call:
/// no row, no directory.
public enum BookImportFailure: Error, Equatable, Sendable {
    /// The file could not be read (missing, no permission, I/O error).
    case unreadable
    /// Of no format NovelHere reads (decision 72): a ZIP archive that holds no book, an old
    /// binary Word file (whatever its name says), Topaz, KFX and PalmDOC files.
    case unsupportedFormat
    /// PLAN 4.3: "此书受 DRM 保护，无法打开" (EPUB, MOBI/AZW3, and a PDF under a security
    /// handler other than the standard password one, such as Adobe's ADEPT).
    case drmProtected
    /// A PDF or Word document that is encrypted: it needs a password to open, which NovelHere
    /// does not ask for (PLAN 4.8, 4.9: refused as locked).
    case passwordProtected
    /// The container was recognized but is broken; also a file named as a binary format
    /// (`.epub`, `.pdf`, `.mobi`, `.docx`, ...) whose content is not of it.
    case corrupt
    /// Larger than the limit for its format (`BookImportOptions.maxSourceBytes`,
    /// `.maxTXTBytes`), or than its importer reads once the file is opened (an FB2 book's
    /// markup, the document inflated from a `.fb2.zip`); `limitBytes` is that limit.
    case tooLarge(limitBytes: Int64)
    /// Longer than its importer reads in characters, formatting, pages or decoded text
    /// (`BookImportError.tooLong`): the RTF character limit, the RTF and Markdown limits on
    /// runs of formatting, a PDF's pages and text, a MOBI or AZW3 book's text and chapters.
    case tooLong
    /// TXT: no encoding could be determined; the user may pick one and import again.
    case encodingUndetermined
    /// The book has no text at all.
    case noText
    /// A scan requires explicit confirmation before recognition.
    case scannedPDF(pages: IndexSet)
    case recognitionFailed(page: Int)
    /// The importing task was canceled.
    case canceled
    /// The catalog refused the rows or could not be written.
    case storage
    /// A re-import of a book that has no row (it was deleted).
    case unknownBook
    /// A file of the book's directory could not be written (`errno` or Cocoa code).
    case fileSystem(code: Int)

    /// The failure an import module's error stands for. The diagnostic text of `malformed`
    /// is dropped: it is not for the user, and it can quote the file.
    public init(_ error: BookImportError) {
        self = switch error {
        case .unreadable: .unreadable
        case .unsupportedFormat: .unsupportedFormat
        case .drmProtected: .drmProtected
        case .passwordProtected: .passwordProtected
        case .tooLarge(let limitBytes): .tooLarge(limitBytes: Int64(limitBytes))
        case .tooLong: .tooLong
        case .malformed, .chapterOutOfRange, .resourceNotFound: .corrupt
        case .encodingUndetermined: .encodingUndetermined
        case .noText: .noText
        }
    }
}

/// Why a book could not be deleted. The steps run in the order `BookCatalog` requires; a
/// failure stops at its step.
public enum BookDeletionFailure: Error, Equatable, Sendable {
    /// Removing the audio failed: nothing of the book was deleted.
    case audio
    /// The rows could not be deleted: the audio is gone, the book is still listed.
    case catalog
}
