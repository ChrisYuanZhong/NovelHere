import Foundation
import CoreModel

/// A plain-text book.
///
/// Storage design: the file is decoded once, normalized with `TextNormalizer`, and kept as ONE
/// UTF-8 buffer (paragraphs joined by "\n"). Chapters are byte ranges of that buffer, so
/// `chapter(at:)` only decodes its own slice and no per-chapter strings are held.
/// - With `Options.cacheDirectory`, the buffer is written to that directory and memory-mapped,
///   together with the chapter index; the next open of the unchanged file with the same options
///   maps the cached text without decoding or scanning again.
/// - Without it, the buffer is held in memory (about 1.5x the size of a GB18030 file).
///
/// Decoding and scanning happen in `init`, synchronously: call it off the main thread. That
/// first pass holds the decoded text as well (measured: ~260 MB peak, 2.7 s on a Mac for a
/// 40 MB GB18030 file); a cache hit takes milliseconds and only maps the file.
public struct TXTBook: BookSource {
    /// Title of chapters that have no heading (text before the first heading, and every part of
    /// a file without headings). Not UI text: the app shows its own localized label for it,
    /// using `chapterInfo(at:)` for part numbers.
    public static let frontChapterTitle = ""

    /// Bumped whenever decoding, normalization or chapter detection changes; cached books
    /// written by another version are rebuilt.
    public static let formatVersion = 2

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
        /// A directory dedicated to this book, for the normalized text and its index.
        public var cacheDirectory: URL?

        public init(
            encoding: String.Encoding? = nil,
            title: String? = nil,
            rules: [ChapterRule] = ChapterRule.defaults,
            maxTitleLength: Int = 60,
            splitLength: Int = 6_000,
            maxChapterLength: Int = 20_000,
            cacheDirectory: URL? = nil
        ) {
            self.encoding = encoding
            self.title = title
            self.rules = rules
            self.maxTitleLength = maxTitleLength
            self.splitLength = splitLength
            self.maxChapterLength = maxChapterLength
            self.cacheDirectory = cacheDirectory
        }

        var chapterSettings: ChapterSettings {
            ChapterSettings(rules: rules, maxTitleLength: maxTitleLength, splitLength: splitLength, maxChapterLength: maxChapterLength)
        }
    }

    public struct ChapterInfo: Sendable, Equatable {
        /// False for text before the first heading and for files without headings.
        public let hasHeading: Bool
        /// 1-based position among the parts a long stretch was cut into; 1 of 1 when not cut.
        public let part: Int
        public let partCount: Int
        public let level: Int
        /// UTF-16 length of the chapter text.
        public let utf16Length: Int
    }

    public let metadata: BookMetadata
    public let toc: [TOCEntry]
    /// The encoding the file was decoded with.
    public let encoding: String.Encoding
    /// How `encoding` was decided; `encodingDetection.isGuess` tells whether to offer a manual choice.
    public let encodingDetection: TXTEncodingDetection
    /// Some bytes were invalid in `encoding` and became U+FFFD.
    public let hadInvalidBytes: Bool
    /// The normalized text came from `Options.cacheDirectory` instead of the source file.
    public let wasLoadedFromCache: Bool

    private let storage: Data
    private let records: [ChapterRecord]

    public var chapterCount: Int { records.count }

    /// Front text of at most this many UTF-16 units (title, author, blurb) is flagged `isFrontMatter`.
    static let frontMatterMaxLength = 1_000

    // MARK: Opening

    public init(url: URL, options: Options = Options()) throws {
        let title = options.title ?? url.deletingPathExtension().lastPathComponent
        let cache = options.cacheDirectory.flatMap { Cache(directory: $0, source: url, options: options) }

        if let cache, let cached = cache.load() {
            self.init(title: title, index: cached.index, storage: cached.text, fromCache: true)
            return
        }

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

        var index = StoredIndex(detection: detection, hadInvalidBytes: decoded.hadInvalidBytes)
        var storage: Data?
        if let cache {
            storage = cache.store(text: decoded.text, settings: options.chapterSettings, index: &index)
        }
        if storage == nil {
            // No cache directory, or it could not be written: keep the text in memory.
            var scanner = ChapterScanner(settings: options.chapterSettings, sink: MemorySink(capacity: decoded.text.utf8.count))
            scanner.scan(rawText: decoded.text)
            index.fill(from: &scanner)
            storage = scanner.sink.data
        }
        guard let storage, !index.records.isEmpty else {
            throw BookImportError.malformed("no text")
        }
        self.init(title: title, index: index, storage: storage, fromCache: false)
    }

    private init(title: String, index: StoredIndex, storage: Data, fromCache: Bool) {
        metadata = BookMetadata(title: title, author: index.author)
        let detection = index.detection
        encoding = detection.encoding
        encodingDetection = detection
        hadInvalidBytes = index.hadInvalidBytes
        wasLoadedFromCache = fromCache
        records = index.records
        toc = Self.tableOfContents(for: index.records)
        self.storage = storage
    }

    // MARK: BookSource

    public func chapter(at index: Int) throws -> ChapterContent {
        guard records.indices.contains(index) else { throw BookImportError.chapterOutOfRange(index) }
        let record = records[index]
        let text = storage.withUnsafeBytes { bytes in
            String(decoding: UnsafeRawBufferPointer(rebasing: bytes[record.start..<record.end]), as: UTF8.self)
        }
        var styleRuns: [ChapterContent.StyleRun] = []
        if record.headingLength > 0 {
            styleRuns.append(.init(range: 0..<record.headingLength, kind: .heading(level: record.level + 1)))
        }
        let isFrontMatter = record.isContentsList || (record.title.isEmpty && record.partCount == 1 && records.count > 1
            && record.utf16Length <= Self.frontMatterMaxLength)
        return ChapterContent(title: record.title, text: text, styleRuns: styleRuns, isFrontMatter: isFrontMatter)
    }

    /// TXT books have no resources.
    public func resource(named name: String) throws -> Data {
        throw BookImportError.resourceNotFound(name)
    }

    public func chapterInfo(at index: Int) -> ChapterInfo? {
        guard records.indices.contains(index) else { return nil }
        let record = records[index]
        return ChapterInfo(
            hasHeading: !record.title.isEmpty,
            part: record.part,
            partCount: record.partCount,
            level: record.level,
            utf16Length: record.utf16Length
        )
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
    private static func tableOfContents(for records: [ChapterRecord]) -> [TOCEntry] {
        records.enumerated().compactMap { index, record in
            guard record.part == 1 || record.title.isEmpty else { return nil }
            return TOCEntry(title: record.title, level: record.level, chapterIndex: index)
        }
    }
}

// MARK: - Index and cache

/// Everything about an opened book except its text; this is what the cache stores.
private struct StoredIndex: Codable {
    var formatVersion = TXTBook.formatVersion
    var sourceKey = ""
    var encodingRawValue: UInt
    var encodingSource: String
    var hadInvalidBytes: Bool
    var author: String?
    var textByteCount = 0
    var records: [ChapterRecord] = []

    private static let sources: [(TXTEncodingDetection.Source, String)] = [
        (.manual, "manual"), (.byteOrderMark, "bom"), (.validUTF8, "utf8"), (.heuristic, "heuristic"), (.fallback, "fallback"),
    ]

    init(detection: TXTEncodingDetection, hadInvalidBytes: Bool) {
        encodingRawValue = detection.encoding.rawValue
        encodingSource = Self.sources.first { $0.0 == detection.source }?.1 ?? "fallback"
        self.hadInvalidBytes = hadInvalidBytes
    }

    var detection: TXTEncodingDetection {
        TXTEncodingDetection(
            encoding: String.Encoding(rawValue: encodingRawValue),
            source: Self.sources.first { $0.1 == encodingSource }?.0 ?? .fallback
        )
    }

    mutating func fill<Sink>(from scanner: inout ChapterScanner<Sink>) {
        records = scanner.finish()
        textByteCount = scanner.byteCount
        author = Self.author(in: scanner.leadingLines)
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
}

private struct Cache {
    let textURL: URL
    let indexURL: URL
    let sourceKey: String

    /// Nil when the source cannot be inspected; the open then fails on reading it.
    init?(directory: URL, source: URL, options: TXTBook.Options) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: source.path),
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        textURL = directory.appendingPathComponent("text.utf8")
        indexURL = directory.appendingPathComponent("index.json")

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let settings = (try? encoder.encode(options.chapterSettings)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        sourceKey = StableHash.sha256Hex([
            "\(TXTBook.formatVersion)",
            "\(size.int64Value)",
            "\(modified.timeIntervalSinceReferenceDate)",
            "\(options.encoding?.rawValue ?? 0)",
            settings,
        ].joined(separator: "|"))
    }

    func load() -> (index: StoredIndex, text: Data)? {
        guard let indexData = try? Data(contentsOf: indexURL),
              let index = try? JSONDecoder().decode(StoredIndex.self, from: indexData),
              index.formatVersion == TXTBook.formatVersion, index.sourceKey == sourceKey,
              let text = try? Data(contentsOf: textURL, options: .alwaysMapped),
              text.count == index.textByteCount,
              !index.records.isEmpty,
              index.records.allSatisfy({ 0 <= $0.start && $0.start <= $0.end && $0.end <= text.count })
        else { return nil }
        return (index, text)
    }

    /// Scans `text` straight into the cache file and maps it. Nil if anything could not be written.
    func store(text: String, settings: ChapterSettings, index: inout StoredIndex) -> Data? {
        let files = FileManager.default
        let temporaryURL = textURL.appendingPathExtension("tmp")
        do {
            try files.createDirectory(at: textURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Remove the old index first: a crash must never leave it next to a different text.
            try? files.removeItem(at: indexURL)
            try? files.removeItem(at: temporaryURL)
            guard files.createFile(atPath: temporaryURL.path, contents: nil) else { return nil }
            let handle = try FileHandle(forWritingTo: temporaryURL)
            var scanner = ChapterScanner(settings: settings, sink: FileSink(handle: handle))
            scanner.scan(rawText: text)
            var sink = scanner.sink
            sink.flush()
            try handle.close()
            guard !sink.failed else {
                try? files.removeItem(at: temporaryURL)
                return nil
            }

            var filled = index
            filled.fill(from: &scanner)
            filled.sourceKey = sourceKey
            try? files.removeItem(at: textURL)
            try files.moveItem(at: temporaryURL, to: textURL)
            let mapped = try Data(contentsOf: textURL, options: .alwaysMapped)
            guard mapped.count == filled.textByteCount else { return nil }
            try JSONEncoder().encode(filled).write(to: indexURL, options: .atomic)
            index = filled
            return mapped
        } catch {
            try? files.removeItem(at: temporaryURL)
            return nil
        }
    }
}
