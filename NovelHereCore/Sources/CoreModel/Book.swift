import Foundation

/// A place in a book: a UTF-16 offset into one chapter's normalized display text.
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
    /// The rule between a chapter and the notes an importer sets after it (a Word
    /// document's footnotes and endnotes; the notes of RTF, HTML and Markdown).
    public static let notesSeparator = "———"
    /// The size of those notes, relative to the body (`StyleRun.Kind.textScale`).
    public static let notesScale = 0.85

    public struct StyleRun: Sendable, Hashable, Codable {
        /// What a run marks.
        ///
        /// `heading`, `emphasis` and `strong` are the structure every format has, drawn
        /// whatever the appearance says. The other kinds are the book's own formatting
        /// (decision 70): what the source marks beyond that, stored as published (source
        /// colors, sizes relative to the book's body text). The reader fits them to the theme
        /// and the appearance at draw time, and draws none of them while
        /// `ReaderAppearance.showsBookFormatting` is off. Listening and search ignore them.
        /// The text is the same with or without them.
        ///
        /// Paragraph kinds (`alignment`, `noIndent`, `block`) cover whole paragraphs: an
        /// importer extends them to the paragraphs they touch.
        public enum Kind: Sendable, Hashable, Codable {
            /// `level` is 1...6, as in h1...h6.
            case heading(level: Int)
            /// The document marks the text as emphasized (`<em>`, `<i>`, Markdown's `*`):
            /// always drawn, slanted where the font has a slant.
            case emphasis
            /// The document marks the text as important (`<strong>`, `<b>`): always drawn
            /// bold.
            case strong
            /// The book's own weight (decision 70): text its style sets at 600 or heavier
            /// where its body text is lighter, beyond what `strong` marks. Drawn as `strong`
            /// is, only while Book Formatting is on; never emitted inside a heading.
            case bold
            /// The book's own slant (decision 70): text its style sets italic or oblique
            /// where its body text is upright, beyond what `emphasis` marks. Drawn as
            /// `emphasis` is, only while Book Formatting is on; never emitted inside a
            /// heading.
            case italic
            /// The text's own color as published (opaque sRGB). Never emitted for text in the
            /// color of the book's body text.
            case color(ReaderColor)
            /// Size relative to the book's body text (1 is the body's size), as published,
            /// within `StyleRun.textScaleRange`; never emitted inside a heading (headings
            /// have the reader's own sizes) or within `textScaleTolerance` of 1.
            case textScale(Double)
            case underline
            case strikethrough
            /// Raised and smaller: footnote markers, ordinals.
            case superscript
            /// Lowered and smaller: chemical formulas.
            case `subscript`
            /// Paragraph kind: how the paragraphs' lines are aligned.
            case alignment(ParagraphAlignment)
            /// Paragraph kind: no first-line indent (centered lines, verse, signatures,
            /// notes set flush).
            case noIndent
            /// Paragraph kind: the paragraphs are set off from the body (a quotation, verse,
            /// a letter, a boxed note). `accent` is the color the source draws its rule or
            /// frame in, as published, when it has one.
            case block(BlockKind, accent: ReaderColor?)
        }

        public enum ParagraphAlignment: String, Sendable, Hashable, Codable {
            case leading, center, trailing, justified
        }

        public enum BlockKind: String, Sendable, Hashable, Codable {
            /// Inset, with a rule on the leading side: quotations, verse, letters.
            case quote
            /// Inset and framed or tinted: notes, sidebars, quoted documents.
            case box
        }

        /// The sizes kept (owner, 2026-12-01: "clamped 0.75–1.5×"). A source size outside
        /// is brought to the nearer end.
        public static let textScaleRange: ClosedRange<Double> = 0.75...1.5
        /// A size this close to the body's is the body's: no run.
        public static let textScaleTolerance = 0.05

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
    /// Normalized display text, as produced by `TextNormalizer`: paragraphs separated by a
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
    /// Locked by a rights-management scheme (EPUB, MOBI/AZW3, a PDF under a security handler
    /// other than the standard password one).
    case drmProtected
    /// Encrypted with a password, which NovelHere does not ask for (PDF, Word).
    case passwordProtected
    /// Larger than the importer reads, `limitBytes` being its limit; found only once the
    /// file is opened (an FB2 book's markup, or the document inflated from a ZIP).
    case tooLarge(limitBytes: Int)
    /// Longer than the importer reads, in characters, runs of formatting, pages or decoded
    /// text rather than file bytes (an RTF of more than 16 million characters, a PDF of more
    /// than 10,000 pages): a sound book NovelHere does not take, not a broken one.
    case tooLong
    /// The container was recognized but is broken; the payload is a diagnostic, not UI text.
    case malformed(String)
    /// The file is read but holds no text at all (an empty or blank document): not broken.
    case noText
    /// No text encoding could be determined (TXT).
    case encodingUndetermined
    case chapterOutOfRange(Int)
    case resourceNotFound(String)
}

/// Logical PDF sections refer to immutable stored positions. A section can start
/// inside a storage chapter, or run through several storage chapters.
public struct PDFNavigation: Equatable, Sendable {
    public let entries: [TOCEntry]

    public init?(_ entries: [TOCEntry]) {
        guard !entries.isEmpty else { return nil }
        self.entries = entries.sorted { $0.position < $1.position }
    }

    public func index(at place: TextPosition) -> Int {
        var low = 0, high = entries.count
        while low < high {
            let mid = (low + high) / 2
            if entries[mid].position <= place { low = mid + 1 } else { high = mid }
        }
        return low - 1 // before the first heading
    }

    public func entry(at place: TextPosition, step: Int = 0) -> TOCEntry? {
        let (i, overflow) = index(at: place).addingReportingOverflow(step)
        return !overflow && entries.indices.contains(i) ? entries[i] : nil
    }

    /// The part of this section inside a single laid-out chapter.
    public func range(at place: TextPosition, map: OffsetMap) -> Range<Int> {
        let start = entry(at: place)
        let end = entry(at: place, step: 1)
        let lower = start?.chapterIndex == place.chapterIndex ? start?.utf16Offset ?? 0 : 0
        let upper = end?.chapterIndex == place.chapterIndex ? end?.utf16Offset ?? map.storedLength : map.storedLength
        return map.shown(fromStored: lower..<upper)
    }
}
