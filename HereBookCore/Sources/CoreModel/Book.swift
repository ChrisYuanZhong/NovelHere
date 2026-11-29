import Foundation

/// A place in a book: a UTF-16 offset into one chapter's normalised display text.
public struct TextPosition: Hashable, Codable, Sendable, Comparable {
    public var chapterIndex: Int
    public var utf16Offset: Int

    public init(chapterIndex: Int, utf16Offset: Int = 0) {
        self.chapterIndex = chapterIndex
        self.utf16Offset = utf16Offset
    }

    public static func < (lhs: TextPosition, rhs: TextPosition) -> Bool {
        (lhs.chapterIndex, lhs.utf16Offset) < (rhs.chapterIndex, rhs.utf16Offset)
    }
}

public struct BookMetadata: Sendable, Codable, Equatable {
    public var title: String
    public var author: String?
    /// BCP 47 tag as declared by the book, e.g. "zh-CN".
    public var language: String?
    /// The publication's own identifier (ISBN, UUID, ...), if it declares one.
    public var identifier: String?
    /// Name to pass to `BookSource.resource(named:)` for the cover image.
    public var coverResource: String?

    public init(
        title: String,
        author: String? = nil,
        language: String? = nil,
        identifier: String? = nil,
        coverResource: String? = nil
    ) {
        self.title = title
        self.author = author
        self.language = language
        self.identifier = identifier
        self.coverResource = coverResource
    }
}

public struct TOCEntry: Sendable, Codable, Equatable {
    public var title: String
    /// 0-based nesting depth.
    public var level: Int
    public var chapterIndex: Int
    /// Anchor inside the chapter's display text.
    public var utf16Offset: Int

    public init(title: String, level: Int = 0, chapterIndex: Int, utf16Offset: Int = 0) {
        self.title = title
        self.level = level
        self.chapterIndex = chapterIndex
        self.utf16Offset = utf16Offset
    }

    public var position: TextPosition {
        TextPosition(chapterIndex: chapterIndex, utf16Offset: utf16Offset)
    }
}

/// One chapter in the internal model every format is converted to.
public struct ChapterContent: Sendable, Equatable, Codable {
    /// Stands in for an attachment (image) inside `text`. One UTF-16 unit.
    public static let attachmentPlaceholder: Character = "\u{FFFC}"

    public struct StyleRun: Sendable, Hashable, Codable {
        public enum Kind: Sendable, Hashable, Codable {
            /// `level` is 1...6, as in h1...h6.
            case heading(level: Int)
            case emphasis
            case strong
        }

        /// UTF-16 offsets into `ChapterContent.text`.
        public var range: Range<Int>
        public var kind: Kind

        public init(range: Range<Int>, kind: Kind) {
            self.range = range
            self.kind = kind
        }
    }

    public struct Attachment: Sendable, Hashable, Codable {
        /// Offset of the U+FFFC placeholder in `ChapterContent.text`.
        public var utf16Offset: Int
        /// Name to pass to `BookSource.resource(named:)`.
        public var resourceName: String
        public var altText: String?

        public init(utf16Offset: Int, resourceName: String, altText: String? = nil) {
            self.utf16Offset = utf16Offset
            self.resourceName = resourceName
            self.altText = altText
        }
    }

    public var title: String
    /// Normalised display text, as produced by `TextNormalizer`: paragraphs separated by a
    /// single "\n", trimmed, never empty, whitespace runs collapsed, NFC.
    public var text: String
    public var styleRuns: [StyleRun]
    public var attachments: [Attachment]
    /// Cover, production notes, copyright pages: listening may skip these.
    public var isFrontMatter: Bool

    public init(
        title: String,
        text: String,
        styleRuns: [StyleRun] = [],
        attachments: [Attachment] = [],
        isFrontMatter: Bool = false
    ) {
        self.title = title
        self.text = text
        self.styleRuns = styleRuns
        self.attachments = attachments
        self.isFrontMatter = isFrontMatter
    }
}

/// An imported book, read one chapter at a time.
public protocol BookSource: Sendable {
    var metadata: BookMetadata { get }
    var toc: [TOCEntry] { get }
    var chapterCount: Int { get }
    func chapter(at index: Int) throws -> ChapterContent
    func resource(named name: String) throws -> Data
}

public enum BookImportError: Error, Equatable, Sendable {
    /// The file could not be read at all (missing, no permission, I/O error).
    case unreadable
    case unsupportedFormat
    case drmProtected
    /// The container was recognised but is broken; the payload is a diagnostic, not UI text.
    case malformed(String)
    /// No text encoding could be determined (TXT).
    case encodingUndetermined
    case chapterOutOfRange(Int)
    case resourceNotFound(String)
}
