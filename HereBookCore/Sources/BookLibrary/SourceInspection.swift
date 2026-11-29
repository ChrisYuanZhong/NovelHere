import CryptoKit
import Foundation
import ListeningContracts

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
    /// hash. Throws `.cancelled` when the task is cancelled while the file is hashed.
    static func inspect(_ url: URL, limits: BookImportOptions) throws(BookImportFailure) -> Facts {
        let size = try LibraryFiles.size(of: url)
        guard size <= limits.maxSourceBytes else { throw .tooLarge(limitBytes: limits.maxSourceBytes) }
        let format = try format(of: url)
        let limit = limits.maxBytes(for: format)
        guard size <= limit else { throw .tooLarge(limitBytes: limit) }
        return Facts(format: format, sha256: try sha256Hex(of: url))
    }

    /// The start of every ZIP archive with at least one entry (a local file header). Whether
    /// the archive is an EPUB is `EPUBBook`'s to say: it throws `.unsupportedFormat` without
    /// an EPUB container.
    static let zipMagic = Data([0x50, 0x4B, 0x03, 0x04])
    static let pdfMagic = Data("%PDF-".utf8)
    /// PalmDB type and creator of MOBI and AZW3 (KF8) books, at byte 60 (MOBI is M7).
    static let mobiMagic = Data("BOOKMOBI".utf8)
    static let palmTypeOffset = 60

    /// `.epub` for a ZIP archive, `.txt` for anything that is not a format the library
    /// refuses (PDF, MOBI/AZW3: `.unsupportedFormat`). Whether a TXT really holds text is
    /// `TXTBook`'s to find out.
    ///
    /// A file named `.epub` that is no ZIP archive is `.corrupt`, not read as TXT: what a
    /// failed download or a damaged copy leaves would otherwise come in as a book of its
    /// bytes (HTML source, or a question about an encoding it never had).
    static func format(of url: URL) throws(BookImportFailure) -> BookFormat {
        let head: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            head = try handle.read(upToCount: palmTypeOffset + mobiMagic.count) ?? Data()
        } catch {
            throw .unreadable
        }
        if head.starts(with: zipMagic) { return .epub }
        if head.starts(with: pdfMagic) || head.dropFirst(palmTypeOffset).starts(with: mobiMagic) {
            throw .unsupportedFormat
        }
        if isNamedEPUB(url) { throw .corrupt }
        return .txt
    }

    /// The file's name says it is an EPUB, so a refusal of its content says it is damaged
    /// rather than of another kind.
    static func isNamedEPUB(_ url: URL) -> Bool {
        url.pathExtension.caseInsensitiveCompare("epub") == .orderedSame
    }

    static let hashChunkBytes = 1 << 20

    /// Streams the file through SHA-256, one chunk in memory at a time.
    static func sha256Hex(of url: URL) throws(BookImportFailure) -> String {
        var hasher = SHA256()
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            while let chunk = try handle.read(upToCount: hashChunkBytes), !chunk.isEmpty {
                hasher.update(data: chunk)
                if Task.isCancelled { throw BookImportFailure.cancelled }
            }
        } catch let failure as BookImportFailure {
            throw failure
        } catch {
            throw .unreadable
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
