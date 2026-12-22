import CoreModel
import CryptoKit
import DOCXImport
import EPUBImport
import FB2Import
import Foundation
import ListeningContracts
import MOBIImport
import PDFImport
import RichTextImport

/// What a file is, before anything of it is converted: its size against the limit, its
/// format by content, and the SHA-256 of its bytes for the duplicate check. Called by
/// `BookLibrary.importBook` and `.reimport`, off the actor.
enum SourceInspection {
    struct Facts: Equatable {
        var format: BookFormat
        /// Lowercase hex, as stored in `source.sha256`.
        var sha256: String
    }

    /// Size first, against the limit for any file (from the file's metadata, so such a file
    /// is never read), then the format and its own limit (from the first bytes), then the
    /// hash. Throws `.canceled` when the task is canceled while the file is hashed.
    static func inspect(_ url: URL, limits: BookImportOptions) throws(BookImportFailure) -> Facts {
        let size = try LibraryFiles.size(of: url)
        guard size <= limits.maxSourceBytes else { throw .tooLarge(limitBytes: limits.maxSourceBytes) }
        let format = try format(of: url)
        let limit = limits.maxBytes(for: format)
        guard size <= limit else { throw .tooLarge(limitBytes: limit) }
        return Facts(format: format, sha256: try sha256Hex(of: url))
    }

    /// The start of every ZIP archive with at least one entry (a local file header): an
    /// EPUB, a Word document or a zipped FB2 book, told apart by the archive's entries.
    static let zipMagic = Data([0x50, 0x4B, 0x03, 0x04])
    static let pdfMagic = Data("%PDF-".utf8)
    /// PalmDB type and creator of a PalmDOC text (PDB/PRC, declined in decision 72), at
    /// `PalmDatabase.typeCreatorOffset` (byte 60) where MOBI books have "BOOKMOBI".
    static let palmDOCMagic = Data("TEXtREAd".utf8)
    /// Bytes read to tell a format: what the FB2 and HTML sniffers look at, which covers
    /// the PDF header's 1,024 and the PalmDB type at 60.
    static let headLength = max(FB2Book.headSampleSize, HTMLBook.sniffLength, 1_024)

    /// The format by the file's content; its name decides only where content cannot:
    /// Markdown, which is text, and HTML that the strict sniff does not take.
    ///
    /// - A ZIP archive is a Word document, a zipped FB2 book or (anything else) an EPUB,
    ///   whose importer then refuses what is none.
    /// - An OLE compound file is `.docx`: `DOCXBook` refuses an old `.doc` and an encrypted
    ///   document with the right reason.
    /// - MOBI and AZW3 both come back `.mobi`; `OpenedSource` tells them apart by opening.
    /// - Topaz, KFX and PalmDOC files are `.unsupportedFormat`.
    /// - A file named as a binary format (EPUB, PDF, MOBI/AZW3, DOCX, FB2, RTF) whose content
    ///   is none of the formats is `.corrupt`, not read as TXT: what a failed download or a
    ///   damaged copy leaves would otherwise come in as a book of its bytes (HTML source, or
    ///   a question about an encoding it never had).
    /// - Anything else is `.txt`; whether it really holds text is `TXTBook`'s to find out.
    static func format(of url: URL) throws(BookImportFailure) -> BookFormat {
        let head: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            head = try handle.read(upToCount: headLength) ?? Data()
        } catch {
            throw .unreadable
        }
        let named = namedFormat(of: url)
        if head.starts(with: zipMagic) { return zipFormat(of: url, named: named) }
        if DOCXBook.isCompoundFile(head: head) { return .docx }
        // The PDF specification allows bytes before the header; a file named as a PDF may
        // have them, any other must start with it (a text about PDFs is no PDF).
        if head.starts(with: pdfMagic) || (named == .pdf && PDFBook.looksLikePDF(head)) { return .pdf }
        if MOBIBook.matches(head: head) { return .mobi }
        if isRefusedPalmOrKindleFile(head, named: named) { throw .unsupportedFormat }
        if RTFBook.matches(head: head) { return .rtf }
        if FB2Book.matches(head: head) { return .fb2 }
        if let named, named.isBinary { throw .corrupt }
        if named == .markdown { return .markdown }
        if HTMLBook.matches(head: head) || named == .html { return .html }
        return .txt
    }

    /// A ZIP archive's format by its entries; an archive that cannot be read is left to the
    /// importer its name points at (EPUB unless named as a Word or FB2 file), which says
    /// what is wrong with it.
    private static func zipFormat(of url: URL, named: BookFormat?) -> BookFormat {
        let fallback: BookFormat = named == .docx || named == .fb2 ? named! : .epub
        guard let archive = try? EPUBArchive(url: url) else { return fallback }
        if archive.contains("META-INF/container.xml") { return .epub }
        if DOCXBook.matches(archive: archive) { return .docx }
        if FB2Book.matches(archive: archive) { return .fb2 }
        return fallback
    }

    /// Topaz, KFX and PalmDOC: formats NovelHere does not open. The Kindle signatures are
    /// short ASCII ("TPZ", "CONT"), so they count only in a binary head or in a file named
    /// as one: a TXT book may well start with "CONTENTS".
    private static func isRefusedPalmOrKindleFile(_ head: Data, named: BookFormat?) -> Bool {
        if head.dropFirst(PalmDatabase.typeCreatorOffset).starts(with: palmDOCMagic) { return true }
        guard MOBIBook.isUnsupportedKindleFormat(head: head) else { return false }
        return hasBinaryBytes(head) || named?.isMOBIFamily == true
    }

    /// Bytes of the head `hasBinaryBytes` looks at.
    static let binarySampleLength = 64

    /// The head holds a control character no text has: C0 controls other than tab, line
    /// feed, vertical tab, form feed and carriage return. The length fields after a
    /// KFX "CONT" or a Topaz "TPZ" have them (a Topaz head need not have a NUL), and so do
    /// the Ion bytes after KFX's DRM wrapper; text in UTF-8 or a legacy encoding has none.
    static func hasBinaryBytes(_ head: Data) -> Bool {
        head.prefix(binarySampleLength).contains { byte in
            byte < 0x20 && ![0x09, 0x0A, 0x0B, 0x0C, 0x0D].contains(byte)
        }
    }

    /// The format the file's name says, nil for a name that says none (or `.zip`, unless it
    /// is `.fb2.zip`).
    static func namedFormat(of url: URL) -> BookFormat? {
        switch url.pathExtension.lowercased() {
        case "txt", "text": .txt
        case "epub": .epub
        case "pdf": .pdf
        case "mobi", "prc": .mobi
        // Topaz books are named .tpz or .azw1: Kindle formats, refused by their content.
        case "azw3", "azw", "kfx", "tpz", "azw1": .azw3
        case "fb2": .fb2
        case "zip": url.deletingPathExtension().pathExtension.lowercased() == "fb2" ? .fb2 : nil
        case "docx", "docm", "dotx", "dotm": .docx
        case "rtf": .rtf
        // The extensions of the system's HTML and XHTML types (`public.html`, `public.xhtml`),
        // which the document types and the file picker offer.
        case "html", "htm", "shtml", "shtm", "xhtml", "xhtm", "xht": .html
        case let ext where MarkdownBook.fileExtensions.contains(ext): .markdown
        default: nil
        }
    }

    /// The file's name says it is of `format` (MOBI and AZW3 count as one), so a refusal of
    /// its content says it is damaged rather than of another kind.
    static func isNamed(_ url: URL, as format: BookFormat) -> Bool {
        let named = namedFormat(of: url)
        return named?.isSameKind(as: format) == true
    }

    static let hashChunkBytes = 1 << 20

    /// Streams the file through SHA-256, one chunk in memory at a time.
    static func sha256Hex(of url: URL) throws(BookImportFailure) -> String {
        var hasher = SHA256()
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            // A chunk read is autoreleased: without a pool of its own each would stay until
            // the import's task lets go, the whole file in memory.
            while try autoreleasepool(invoking: {
                guard let chunk = try handle.read(upToCount: hashChunkBytes), !chunk.isEmpty else { return false }
                hasher.update(data: chunk)
                return true
            }) {
                try BookLibrary.checkCancellation()
            }
        } catch let failure as BookImportFailure {
            throw failure
        } catch {
            throw .unreadable
        }
        return StableHash.hex(hasher.finalize())
    }
}

extension BookFormat {
    /// A format whose files are not text: one named so that does not hold it is damaged.
    var isBinary: Bool {
        switch self {
        case .epub, .pdf, .mobi, .azw3, .fb2, .docx, .rtf: true
        case .txt, .html, .markdown: false
        }
    }
}
