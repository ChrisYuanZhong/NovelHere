import Foundation
import CoreModel

/// A plain-text book.
///
/// The file is decoded once, normalized with `TextNormalizer`, and held as ONE UTF-8 buffer
/// (paragraphs joined by "\n"), about 1.5x the size of a GB18030 file. Chapters are byte
/// ranges of that buffer (`TXTChapterSpan`), so `chapter(at:)` only decodes its own slice
/// and no per-chapter strings are held. The library converts every chapter once, at import,
/// into the book's own text file and serves the chapters from there.
///
/// Decoding and scanning happen in `init`, synchronously: call it off the main thread. That
/// pass holds the decoded text as well (measured: ~260 MB peak, 2.7 s on a Mac for a 40 MB
/// GB18030 file).
public struct TXTBook: BookSource {
    public struct Options: Sendable {
        /// Manual encoding override; nil detects (see `TXTEncoding.detect`).
        public var encoding: String.Encoding?
        /// Book title; nil uses the file name without its extension.
        public var title: String?
        public var rules: [ChapterRule]
        /// Longest line, in UTF-16 units, that may be a heading.
        public var maxTitleLength: Int
        /// Size, in UTF-16 units, of the parts a long stretch is cut into. A part holds whole
        /// paragraphs up to this size (one longer paragraph stays whole), and a remainder under
        /// a quarter of it joins the last part.
        public var splitLength: Int
        /// A stretch between two headings (or a file without headings) longer than this is cut
        /// into parts at paragraph boundaries. A single paragraph longer than this (a file
        /// without line breaks) is itself broken up, after a sentence end where possible.
        public var maxChapterLength: Int

        public init(
            encoding: String.Encoding? = nil,
            title: String? = nil,
            rules: [ChapterRule] = ChapterRule.defaults,
            maxTitleLength: Int = 60,
            splitLength: Int = 6_000,
            maxChapterLength: Int = 20_000
        ) {
            self.encoding = encoding
            self.title = title
            self.rules = rules
            self.maxTitleLength = maxTitleLength
            self.splitLength = splitLength
            self.maxChapterLength = maxChapterLength
        }

        var chapterSettings: ChapterSettings {
            ChapterSettings(rules: rules, maxTitleLength: maxTitleLength, splitLength: splitLength, maxChapterLength: maxChapterLength)
        }
    }

    public let metadata: BookMetadata
    public let toc: [TOCEntry]
    /// The encoding the file was decoded with.
    public let encoding: String.Encoding
    /// How `encoding` was decided; `encodingDetection.isGuess` tells whether to offer a manual choice.
    public let encodingDetection: TXTEncodingDetection
    /// Some bytes were invalid in `encoding` and became U+FFFD.
    public let hadInvalidBytes: Bool

    private let storage: Data
    /// The chapters, in order.
    let spans: [TXTChapterSpan]

    public var chapterCount: Int { spans.count }

    /// Front text of at most this many UTF-16 units (title, author, blurb) is flagged `isFrontMatter`.
    static let frontMatterMaxLength = 1_000

    // MARK: Opening

    public init(url: URL, options: Options = Options()) throws {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw BookImportError.unreadable
        }
        let detection = options.encoding.map { TXTEncodingDetection(encoding: $0, source: .manual) }
            ?? TXTEncoding.detect(data)
        guard let decoded = TXTEncoding.decode(data, as: detection.encoding) else {
            throw BookImportError.encodingUndetermined
        }
        // A manual choice is honored even when the result looks wrong; the user can pick again.
        guard detection.source == .manual || TXTEncoding.looksLikeText(decoded.text) else {
            throw BookImportError.encodingUndetermined
        }

        var scanner = ChapterScanner(settings: options.chapterSettings, sink: MemorySink(capacity: decoded.text.utf8.count))
        scanner.scan(rawText: decoded.text)
        let spans = scanner.finish()
        guard !spans.isEmpty else {
            throw BookImportError.malformed("no text")
        }
        metadata = BookMetadata(
            title: options.title ?? url.deletingPathExtension().lastPathComponent,
            author: Self.author(in: scanner.leadingLines))
        encoding = detection.encoding
        encodingDetection = detection
        hadInvalidBytes = decoded.hadInvalidBytes
        self.spans = spans
        toc = Self.tableOfContents(for: spans)
        storage = scanner.sink.data
    }

    /// "作者：xxx" / "作者:xxx" (also after other fields on the same line) or "Author: xxx".
    private static func author(in lines: [String]) -> String? {
        let patterns = [
            "(?:^|[ ,，。;；|｜])作 ?者 ?[:：] ?([^ ,，。;；:：|｜]{1,30})",
            "^(?i:author) ?[:：] ?(.{1,60})$",
        ]
        for pattern in patterns {
            guard let expression = try? NSRegularExpression(pattern: pattern) else { continue }
            for line in lines {
                let range = NSRange(line.startIndex..., in: line)
                if let match = expression.firstMatch(in: line, range: range),
                   let nameRange = Range(match.range(at: 1), in: line) {
                    return String(line[nameRange])
                }
            }
        }
        return nil
    }

    // MARK: BookSource

    public func chapter(at index: Int) throws -> ChapterContent {
        guard spans.indices.contains(index) else { throw BookImportError.chapterOutOfRange(index) }
        let span = spans[index]
        let text = storage.withUnsafeBytes { bytes in
            String(decoding: UnsafeRawBufferPointer(rebasing: bytes[span.start..<span.end]), as: UTF8.self)
        }
        var styleRuns: [ChapterContent.StyleRun] = []
        if span.headingLength > 0 {
            styleRuns.append(.init(range: 0..<span.headingLength, kind: .heading(level: span.level + 1)))
        }
        let isFrontMatter = span.isContentsList || (span.title.isEmpty && span.partCount == 1 && spans.count > 1
            && span.utf16Length <= Self.frontMatterMaxLength)
        return ChapterContent(title: span.title, text: text, styleRuns: styleRuns, isFrontMatter: isFrontMatter)
    }

    /// TXT books have no resources.
    public func resource(named name: String) throws -> Data {
        throw BookImportError.resourceNotFound(name)
    }

    // MARK: TOC preview

    /// The TOC this book would get with other rules, without reopening it. Chapter indices
    /// refer to that hypothetical book: reopen with the new rules to use them.
    public func previewTOC(rules: [ChapterRule], options: Options = Options()) -> [TOCEntry] {
        var options = options
        options.rules = rules
        var scanner = ChapterScanner(settings: options.chapterSettings, sink: NullSink())
        storage.withUnsafeBytes { scanner.scan(normalizedUTF8: $0.bindMemory(to: UInt8.self)) }
        return Self.tableOfContents(for: scanner.finish())
    }

    /// The TOC that decoded text would get with `rules` (which replace `options.rules`).
    public static func previewTOC(text: String, rules: [ChapterRule], options: Options = Options()) -> [TOCEntry] {
        var options = options
        options.rules = rules
        var scanner = ChapterScanner(settings: options.chapterSettings, sink: NullSink())
        scanner.scan(rawText: text)
        return tableOfContents(for: scanner.finish())
    }

    /// For each of a TXT book's chapters, whether it runs on from the chapter before it: a
    /// later part of a stretch cut into parts (`Options.maxChapterLength`), which a reader
    /// may join to it as one text. Told from the book's table of contents alone (`toc`, as
    /// stored), so a book imported before needs nothing more: a later part of a headed
    /// chapter has no entry, and a part of untitled text (before the first heading, or a
    /// whole file without headings) has an untitled one, while the first part of every
    /// headed chapter has its title. A contents list found after an opening long enough to
    /// be cut is untitled too, and is taken as running on from it.
    public static func continuations(chapterCount: Int, toc: [TOCEntry]) -> [Bool] {
        let titled = Set(toc.filter { !$0.title.isEmpty }.map(\.chapterIndex))
        return (0..<max(chapterCount, 0)).map { $0 > 0 && !titled.contains($0) }
    }

    /// One entry per heading, plus one per untitled part so heading-less text stays navigable.
    /// Later parts of a long headed chapter get no entry.
    private static func tableOfContents(for spans: [TXTChapterSpan]) -> [TOCEntry] {
        spans.enumerated().compactMap { index, span in
            guard span.part == 1 || span.title.isEmpty else { return nil }
            return TOCEntry(title: span.title, level: span.level, chapterIndex: index)
        }
    }
}
