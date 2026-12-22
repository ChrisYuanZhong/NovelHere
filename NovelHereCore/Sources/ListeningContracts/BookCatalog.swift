import CoreModel
import Foundation

// How an imported book is stored (PLAN 4.1-4.3, 11).
//
// A book is converted ONCE, at import, into the internal model, and the result is frozen:
// positions, bookmarks and the hashes that keep stored audio valid all point into that
// text, so it must not change when a later app version normalizes or converts differently.
//
//   Application Support/Books/<bookID>/
//     source.<ext>   the imported file as it was (re-import, another encoding or chapter
//                    rule, EPUB images and cover)
//     text.utf8      the normalized display text of every chapter, UTF-8, chapters back to
//                    back in order with nothing between them; written once (temp file,
//                    sync, rename) and then only read, memory-mapped
//
// SQLite holds everything else: one `BookRecord` and one `ChapterRecord` per chapter, which
// says where the chapter's bytes are in text.utf8. Reading a chapter is one row and one
// slice of the mapped file. TXT and EPUB are stored the same way: TXT is transcoded once
// and indexed by offset (PLAN 4.2), EPUB chapters are converted at import (PLAN 4.3).
//
// `BookLibrary` owns the directory and writes the files; `Storage` owns the rows. A book
// exists once its rows do: the files are written first, the rows in one transaction after,
// and a directory without a book row is removed at the next launch.

/// The raw values are stored and name the source copy (`source.<rawValue>`).
public enum BookFormat: String, Sendable, Hashable, Codable, CaseIterable {
    case txt
    case epub
    /// MOBI 6 (PalmDB, the older Mobipocket text); a file that also holds a KF8 book is `azw3`.
    case mobi
    /// KF8, also inside a combined MOBI file.
    case azw3
    /// Reflowed text (decision 71).
    case pdf
    /// FictionBook 2, plain or zipped (.fb2.zip).
    case fb2
    case docx
    case rtf
    /// A single HTML or XHTML file.
    case html
    case markdown = "md"

    /// MOBI or AZW3: one family of Kindle books, which of the two decided by the file's
    /// content (a combined or KF8 file is AZW3 whatever its name), so an updated file of a
    /// book may well be the other one.
    public var isMOBIFamily: Bool { self == .mobi || self == .azw3 }

    /// The same format, MOBI and AZW3 counting as one (`isMOBIFamily`).
    public func isSameKind(as other: BookFormat) -> Bool {
        self == other || (isMOBIFamily && other.isMOBIFamily)
    }
}

/// One imported book (PLAN 11 `book`).
public struct BookRecord: Sendable, Equatable, Codable, Identifiable {
    /// Made at import (a UUID string). It is `StoredPiece.bookID` and the directory name.
    public var id: String
    public var metadata: BookMetadata
    public var format: BookFormat
    /// Name of the imported file inside the book's directory, e.g. "source.epub".
    public var sourceFileName: String
    /// For TXT: the IANA name of the encoding the file was decoded with, so a re-import
    /// decodes the same way unless the user picks another.
    public var sourceEncoding: String?
    /// The table of contents, positions resolved into the stored chapter texts.
    public var toc: [TOCEntry]
    public var chapterCount: Int
    public var importedAt: Date
    /// Which importers the chapters' style runs come from (`BookLibrary.currentStyleVersion`
    /// when they were imported or restyled). 0 is a book imported before the book's own
    /// formatting was kept (decision 70): its runs are recomputed from the kept source
    /// (`BookCatalog.restyle`), its text never.
    public var styleVersion: Int

    public init(
        id: String, metadata: BookMetadata, format: BookFormat, sourceFileName: String,
        sourceEncoding: String? = nil, toc: [TOCEntry], chapterCount: Int, importedAt: Date, styleVersion: Int = 0
    ) {
        self.id = id
        self.metadata = metadata
        self.format = format
        self.sourceFileName = sourceFileName
        self.sourceEncoding = sourceEncoding
        self.toc = toc
        self.chapterCount = chapterCount
        self.importedAt = importedAt
        self.styleVersion = styleVersion
    }
}

/// One chapter of an imported book (PLAN 11 `chapter`): everything of `ChapterContent`
/// except the text, and where the text is.
public struct ChapterRecord: Sendable, Equatable, Codable {
    public var bookID: String
    public var index: Int
    public var title: String
    /// The chapter's bytes in the book's text file.
    public var textByteRange: Range<Int>
    /// UTF-16 length of the text: the upper bound of every offset into the chapter.
    public var utf16Length: Int
    /// `StableHash.sha256Hex` of the chapter's UTF-8 bytes. Stored with every position
    /// (PLAN 4.1), so a position can tell whether the text under it is still the same.
    public var textHash: String
    public var isFrontMatter: Bool
    public var styleRuns: [ChapterContent.StyleRun]
    public var attachments: [ChapterContent.Attachment]

    public init(
        bookID: String, index: Int, title: String, textByteRange: Range<Int>, utf16Length: Int,
        textHash: String, isFrontMatter: Bool = false,
        styleRuns: [ChapterContent.StyleRun] = [], attachments: [ChapterContent.Attachment] = []
    ) {
        self.bookID = bookID
        self.index = index
        self.title = title
        self.textByteRange = textByteRange
        self.utf16Length = utf16Length
        self.textHash = textHash
        self.isFrontMatter = isFrontMatter
        self.styleRuns = styleRuns
        self.attachments = attachments
    }

    /// The record of a converted chapter whose UTF-8 bytes are written to the text file
    /// starting at `byteOffset`. The next chapter starts at `textByteRange.upperBound`.
    public init(bookID: String, index: Int, content: ChapterContent, byteOffset: Int) {
        let bytes = Data(content.text.utf8)
        self.init(
            bookID: bookID, index: index, title: content.title,
            textByteRange: byteOffset..<byteOffset + bytes.count,
            utf16Length: content.text.utf16.count,
            textHash: StableHash.sha256Hex(bytes),
            isFrontMatter: content.isFrontMatter,
            styleRuns: content.styleRuns, attachments: content.attachments)
    }

    /// The chapter, given the book's text file (memory-mapped or not). Nil when the file
    /// does not hold these bytes any more: too short, or the hash differs.
    public func content(inTextFile file: Data) -> ChapterContent? {
        guard textByteRange.lowerBound >= 0, textByteRange.upperBound <= file.count else { return nil }
        let start = file.startIndex + textByteRange.lowerBound
        let slice = file[start..<start + textByteRange.count]
        guard StableHash.sha256Hex(Data(slice)) == textHash else { return nil }
        return ChapterContent(
            title: title, text: String(decoding: slice, as: UTF8.self),
            styleRuns: styleRuns, attachments: attachments, isFrontMatter: isFrontMatter)
    }
}

/// A chapter as a book's outline lists it: a `ChapterRecord` without its style runs and
/// attachments, whose JSON costs most of reading a chapter row, nor where its text is.
public struct ChapterSummary: Sendable, Equatable {
    public var index: Int
    public var title: String
    public var utf16Length: Int
    /// `ChapterRecord.textHash`.
    public var textHash: String
    public var isFrontMatter: Bool

    public init(index: Int, title: String, utf16Length: Int, textHash: String, isFrontMatter: Bool) {
        self.index = index
        self.title = title
        self.utf16Length = utf16Length
        self.textHash = textHash
        self.isFrontMatter = isFrontMatter
    }
}

/// New style runs for one stored chapter (`BookCatalog.restyle`, decision 70).
public struct ChapterRestyle: Sendable, Equatable {
    public var index: Int
    /// The `ChapterRecord.textHash` the runs were made for: a chapter whose hash is another
    /// keeps its runs, since they would point into text it does not have.
    public var textHash: String
    public var styleRuns: [ChapterContent.StyleRun]

    public init(index: Int, textHash: String, styleRuns: [ChapterContent.StyleRun]) {
        self.index = index
        self.textHash = textHash
        self.styleRuns = styleRuns
    }
}

/// The library's rows.
///
/// Implemented by `Storage` on SQLite and by in-memory fakes in tests. Called by
/// `BookLibrary` (import, re-import, restyle, delete, serving chapters); the UI observes the
/// list through `Storage`'s own observation API.
///
/// Invariants:
/// - Every method is one transaction: it happens completely or not at all. When it
///   returns, the change survives the death of the process and a crash of the OS; a power
///   cut may lose the newest transactions (each as a whole). Calls are synchronous and may
///   come from any thread.
/// - `insert` and `replaceContents` refuse (throw) chapters that do not belong to the
///   book, are not numbered 0..<chapterCount without a gap, or whose byte ranges are not
///   back to back from 0 in index order.
/// - `replaceContents` keeps the book's id and with it positions, bookmarks and stored
///   audio (PLAN 2: "re-import of an updated file keeps position and audio"). Audio stays
///   valid sentence by sentence through its TTS-text hashes. The rows of a chapter that
///   moved (`moves[old] = new`) get the new index in the same transaction; the rows of an
///   old chapter with no entry keep their index (their hashes no longer match, retention
///   evicts the audio in time).
/// - `restyle` changes the style runs of chapters and the book's `styleVersion`, nothing
///   else: not the text, titles, attachments or hashes, and no row of another table.
/// - `deleteBook` removes the book's rows in every table (chapters, positions, bookmarks,
///   the book's own replacement rules, audio pieces, downloads and their voices). Files
///   are the caller's business.
/// - **Order of deleting a book** (the app's delete action follows it): stop playback and
///   scheduling for the book; `AudioStore` removes the book's audio (open sinks end, their
///   readers get `PieceReadError.removed`, rows go, then `Audio/<bookID>/`); then
///   `BookLibrary` deletes the book (`deleteBook`, then `Books/<bookID>/`). The cascade to
///   audio pieces is a safety net for rows that step left behind, not the way audio is
///   removed: `AudioStore` is not told about it.
public protocol BookCatalog: Sendable {
    func insert(_ book: BookRecord, chapters: [ChapterRecord]) throws
    /// Replaces the book row and all its chapters. `moves` maps the index of each old
    /// chapter that is the same chapter in the new version to its new index (an entry with
    /// the same index on both sides changes nothing); `BookLibrary` works it out from the
    /// chapters' text hashes.
    func replaceContents(of book: BookRecord, chapters: [ChapterRecord], movingChapters moves: [Int: Int]) throws
    /// Gives a book's chapters new style runs and the book `version`, when its
    /// `styleVersion` is still `expectedVersion` (no re-import or other restyle came in
    /// between). Each chapter's runs are replaced only while its text hash is the one given.
    /// Returns how many chapters took their runs; nil, having changed nothing, when the book
    /// has no row or another style version.
    func restyle(bookID: String, from expectedVersion: Int, to version: Int, chapters: [ChapterRestyle]) throws -> Int?
    func book(id: String) throws -> BookRecord?
    /// Every book, most recently imported first.
    func books() throws -> [BookRecord]
    /// The id of every book, without reading the rows' tables of contents.
    func bookIDs() throws -> Set<String>
    /// The ids of the books whose `styleVersion` is older than `version`, most recently
    /// imported first.
    func bookIDs(styledBefore version: Int) throws -> [String]
    func chapter(bookID: String, index: Int) throws -> ChapterRecord?
    /// In index order.
    func chapters(bookID: String) throws -> [ChapterRecord]
    /// In index order, without reading style runs and attachments.
    func chapterSummaries(bookID: String) throws -> [ChapterSummary]
    /// Deleting a book that does not exist is not an error.
    func deleteBook(id: String) throws
}
