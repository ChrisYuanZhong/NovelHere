import Foundation
import CoreModel

/// One chapter as a byte range of the book's normalised UTF-8 text.
struct ChapterRecord: Codable, Sendable, Equatable {
    var start: Int
    /// Exclusive; the "\n" that separates chapters is in neither.
    var end: Int
    /// The heading line, or "" for text before the first heading.
    var title: String
    var level: Int
    /// 1-based position among the parts a long stretch was cut into.
    var part: Int
    var partCount: Int
    /// UTF-16 length of the heading line the text starts with; 0 when there is none.
    var headingLength: Int
    var utf16Length: Int
    /// A contents list found in the text (heading lines only): front matter, not a chapter.
    var isContentsList = false
}

struct ChapterSettings: Codable, Sendable, Equatable {
    var rules: [ChapterRule]
    var maxTitleLength: Int
    var splitLength: Int
    var maxChapterLength: Int
}

/// UTF-16 length of well-formed UTF-8.
func utf16Length(ofUTF8 bytes: UnsafeBufferPointer<UInt8>) -> Int {
    var length = 0
    for byte in bytes where byte & 0xC0 != 0x80 {
        length += byte >= 0xF0 ? 2 : 1
    }
    return length
}

/// Receives normalised paragraphs in order, with their byte offsets in the joined text, and
/// produces the chapter index: a chapter starts at every heading line, and a stretch longer
/// than `maxChapterLength` is cut at paragraph boundaries into parts of about `splitLength`.
struct ChapterIndexBuilder {
    private struct Stretch {
        var title: String
        var kind: ChapterRule.Kind?
        var headingLength: Int
        var start: Int
        var end: Int
        var paragraphCount = 0
        /// Start offsets and UTF-16 lengths of the parts so far.
        var parts: [(start: Int, length: Int)]
    }

    private let matchers: [(expression: NSRegularExpression, kind: ChapterRule.Kind)]
    /// All patterns as one alternation: most short lines are dialogue, and one search rules them out.
    private let prefilter: NSRegularExpression?
    private let maxTitleLength: Int
    private let splitLength: Int
    private let maxChapterLength: Int

    private var stretch: Stretch?
    private var records: [ChapterRecord] = []
    private var kinds: [ChapterRule.Kind?] = []

    init(settings: ChapterSettings) {
        matchers = settings.rules.compactMap { rule in
            guard rule.isEnabled, let expression = try? NSRegularExpression(pattern: rule.pattern) else { return nil }
            return (expression, rule.kind)
        }
        let patterns = matchers.map(\.expression.pattern)
        // Joining would renumber capture groups, so patterns with back-references are tried one by one.
        let hasBackReference = patterns.contains { $0.range(of: #"\\[1-9k]"#, options: .regularExpression) != nil }
        prefilter = patterns.count > 1 && !hasBackReference
            ? try? NSRegularExpression(pattern: patterns.map { "(?:\($0))" }.joined(separator: "|"))
            : nil
        maxTitleLength = settings.maxTitleLength
        splitLength = max(1, settings.splitLength)
        maxChapterLength = max(splitLength, settings.maxChapterLength)
    }

    mutating func add(paragraph: UnsafeBufferPointer<UInt8>, at offset: Int) {
        let length = utf16Length(ofUTF8: paragraph)
        if length <= maxTitleLength, let kind = headingKind(of: paragraph, length: length) {
            let title = String(decoding: paragraph, as: UTF8.self)
            // Some files print every heading twice; the repeat stays in the chapter as text.
            let repeatsHeading = stretch.map { $0.paragraphCount == 1 && $0.kind != nil && $0.title == title } ?? false
            if !repeatsHeading {
                closeStretch()
                stretch = Stretch(title: title, kind: kind, headingLength: length, start: offset, end: offset, parts: [])
            }
        }
        var current = stretch ?? Stretch(title: "", kind: nil, headingLength: 0, start: offset, end: offset, parts: [])
        stretch = nil   // keep `parts` uniquely referenced while it is edited
        if let last = current.parts.indices.last, current.parts[last].length + 1 + length <= splitLength {
            current.parts[last].length += 1 + length
        } else {
            current.parts.append((offset, length))
        }
        current.paragraphCount += 1
        current.end = offset + paragraph.count
        stretch = current
    }

    /// This many headings in a row with no text between them are a contents list.
    static let contentsListMinimum = 3

    /// Many files open with "目录" and every chapter title. Indexed as chapters, each title
    /// would appear twice in the TOC and be read out as an empty chapter. Such a run becomes
    /// one untitled, flagged stretch, joined to the untitled front text when it follows it.
    private mutating func foldContentsLists() {
        var folded: [ChapterRecord] = []
        var foldedKinds: [ChapterRule.Kind?] = []
        var index = 0
        while index < records.count {
            var end = index
            while end < records.count, kinds[end] != nil, records[end].partCount == 1,
                  records[end].utf16Length == records[end].headingLength {
                end += 1
            }
            guard end - index >= Self.contentsListMinimum else {
                let stop = max(end, index + 1)
                folded += records[index..<stop]
                foldedKinds += kinds[index..<stop]
                index = stop
                continue
            }
            var list = ChapterRecord(
                start: records[index].start, end: records[end - 1].end, title: "", level: 0, part: 1, partCount: 1,
                headingLength: 0,
                utf16Length: records[index..<end].reduce(0) { $0 + $1.utf16Length } + (end - index - 1),
                isContentsList: true)
            if let front = folded.last, front.title.isEmpty, front.partCount == 1 {
                list.start = front.start
                list.utf16Length += front.utf16Length + 1
                folded.removeLast()
                foldedKinds.removeLast()
            }
            folded.append(list)
            foldedKinds.append(nil)
            index = end
        }
        records = folded
        kinds = foldedKinds
    }

    mutating func finish() -> [ChapterRecord] {
        closeStretch()
        foldContentsLists()
        // Two levels only when both kinds of heading exist; a chapter is nested once a volume has opened.
        let nested = kinds.contains(.volume) && kinds.contains(.chapter)
        var insideVolume = false
        for index in records.indices {
            if kinds[index] == .volume { insideVolume = true }
            records[index].level = nested && insideVolume && kinds[index] == .chapter ? 1 : 0
        }
        return records
    }

    private func headingKind(of paragraph: UnsafeBufferPointer<UInt8>, length: Int) -> ChapterRule.Kind? {
        guard !matchers.isEmpty else { return nil }
        let line = String(decoding: paragraph, as: UTF8.self)
        let range = NSRange(location: 0, length: length)
        if let prefilter, prefilter.firstMatch(in: line, range: range) == nil { return nil }
        return matchers.first { $0.expression.firstMatch(in: line, range: range) != nil }?.kind
    }

    private mutating func closeStretch() {
        guard let stretch else { return }
        self.stretch = nil
        var parts = stretch.parts
        let total = parts.reduce(0) { $0 + $1.length } + parts.count - 1
        if total <= maxChapterLength {
            parts = [(stretch.start, total)]
        } else if parts.count > 1, let last = parts.last, last.length < splitLength / 4 {
            // Do not leave a sliver at the end.
            parts.removeLast()
            parts[parts.count - 1].length += 1 + last.length
        }
        for (index, part) in parts.enumerated() {
            let end = index + 1 < parts.count ? parts[index + 1].start - 1 : stretch.end
            records.append(ChapterRecord(
                start: part.start,
                end: end,
                title: stretch.title,
                level: 0,
                part: index + 1,
                partCount: parts.count,
                headingLength: index == 0 ? stretch.headingLength : 0,
                utf16Length: part.length
            ))
            kinds.append(stretch.kind)
        }
    }
}

/// Where the normalised UTF-8 text goes while a book is scanned.
protocol ByteSink {
    mutating func write(_ bytes: UnsafeBufferPointer<UInt8>)
}

/// Discards the text; used when only the chapter index is wanted.
struct NullSink: ByteSink {
    mutating func write(_ bytes: UnsafeBufferPointer<UInt8>) {}
}

struct MemorySink: ByteSink {
    var data: Data

    init(capacity: Int) {
        data = Data()
        data.reserveCapacity(capacity)
    }

    mutating func write(_ bytes: UnsafeBufferPointer<UInt8>) { data.append(bytes) }
}

/// Buffered file writer. A write error is remembered, not thrown, so the scan can finish.
struct FileSink: ByteSink {
    private let handle: FileHandle
    private var buffer = Data()
    private(set) var failed = false

    init(handle: FileHandle) {
        self.handle = handle
        buffer.reserveCapacity(1 << 18)
    }

    mutating func write(_ bytes: UnsafeBufferPointer<UInt8>) {
        buffer.append(bytes)
        if buffer.count >= 1 << 18 { flush() }
    }

    mutating func flush() {
        guard !buffer.isEmpty else { return }
        if !failed {
            do { try handle.write(contentsOf: buffer) } catch { failed = true }
        }
        buffer.removeAll(keepingCapacity: true)
    }
}

/// Turns decoded text into the book's storage form and its chapter index in one pass:
/// raw text -> `TextNormalizer` (block by block) -> paragraphs joined by "\n" -> sink + index.
struct ChapterScanner<Sink: ByteSink> {
    private(set) var sink: Sink
    private var builder: ChapterIndexBuilder
    private let maxParagraphLength: Int
    private let pieceLength: Int
    private(set) var byteCount = 0
    /// The first short paragraphs, for metadata detection.
    private(set) var leadingLines: [String] = []

    init(settings: ChapterSettings, sink: Sink) {
        self.sink = sink
        builder = ChapterIndexBuilder(settings: settings)
        pieceLength = max(1, settings.splitLength)
        maxParagraphLength = max(pieceLength, settings.maxChapterLength)
    }

    /// Feeds raw (not yet normalised) text.
    mutating func scan(rawText: String) {
        var text = rawText
        text.makeContiguousUTF8()
        text.utf8.withContiguousStorageIfAvailable { bytes in
            // Normalise in blocks that end on a line break, so no paragraph is cut.
            var start = 0
            while start < bytes.count {
                var end = min(start + (1 << 16), bytes.count)
                while end < bytes.count, bytes[end - 1] != 0x0A, bytes[end - 1] != 0x0D { end += 1 }
                var block = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<end]), as: UTF8.self)
                // U+FFFC marks an attachment in the book model, and TXT has none: one left over
                // from a web page or word processor would be a placeholder without an attachment.
                if block.unicodeScalars.contains("\u{FFFC}") {
                    block.unicodeScalars.removeAll { $0 == "\u{FFFC}" }
                }
                var normalized = TextNormalizer.normalize(block)
                normalized.makeContiguousUTF8()
                normalized.utf8.withContiguousStorageIfAvailable { scan(normalizedUTF8: $0) }
                start = end
            }
        }
    }

    /// Feeds text that is already in normal form (the stored text of an open book).
    mutating func scan(normalizedUTF8 bytes: UnsafeBufferPointer<UInt8>) {
        var start = 0
        for index in 0...bytes.count where index == bytes.count || bytes[index] == 0x0A {
            if index > start { add(paragraph: UnsafeBufferPointer(rebasing: bytes[start..<index])) }
            start = index + 1
        }
    }

    mutating func finish() -> [ChapterRecord] {
        builder.finish()
    }

    private mutating func add(paragraph: UnsafeBufferPointer<UInt8>) {
        // A "paragraph" longer than a whole chapter (a file with no line breaks) is broken up,
        // otherwise it could never be split or displayed.
        if paragraph.count > maxParagraphLength, utf16Length(ofUTF8: paragraph) > maxParagraphLength {
            var rest = paragraph
            while !rest.isEmpty {
                let cut = Self.breakOffset(in: rest, limit: pieceLength)
                emit(Self.trimmingSpaces(UnsafeBufferPointer(rebasing: rest[..<cut])))
                rest = UnsafeBufferPointer(rebasing: rest[cut...])
            }
        } else {
            emit(paragraph)
        }
    }

    private mutating func emit(_ paragraph: UnsafeBufferPointer<UInt8>) {
        guard !paragraph.isEmpty else { return }
        if byteCount > 0 {
            withUnsafeBytes(of: UInt8(0x0A)) { sink.write($0.bindMemory(to: UInt8.self)) }
            byteCount += 1
        }
        builder.add(paragraph: paragraph, at: byteCount)
        sink.write(paragraph)
        byteCount += paragraph.count
        if leadingLines.count < 20 && paragraph.count <= 300 {
            leadingLines.append(String(decoding: paragraph, as: UTF8.self))
        }
    }

    /// Byte offset to cut at: after the last sentence end within `limit` UTF-16 units if there
    /// is one in the second half, else at the limit. Always on a character boundary.
    private static func breakOffset(in bytes: UnsafeBufferPointer<UInt8>, limit: Int) -> Int {
        var units = 0
        var index = 0
        var sentenceEnd = 0
        while index < bytes.count {
            let lead = bytes[index]
            let size = lead < 0x80 ? 1 : lead < 0xE0 ? 2 : lead < 0xF0 ? 3 : 4
            let width = size == 4 ? 2 : 1
            if units + width > limit && index > 0 { break }
            units += width
            index = min(index + size, bytes.count)
            if units * 2 >= limit && isSentenceEnd(bytes, at: index - size, size: size) { sentenceEnd = index }
        }
        if index == bytes.count { return index }
        return sentenceEnd > 0 ? sentenceEnd : index
    }

    private static func isSentenceEnd(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int, size: Int) -> Bool {
        if size == 1 { return bytes[index] == 0x2E || bytes[index] == 0x21 || bytes[index] == 0x3F }
        guard size == 3 else { return false }
        let scalar = (UInt32(bytes[index] & 0x0F) << 12) | (UInt32(bytes[index + 1] & 0x3F) << 6) | UInt32(bytes[index + 2] & 0x3F)
        return scalar == 0x3002 || scalar == 0xFF01 || scalar == 0xFF1F   // 。！？
    }

    private static func trimmingSpaces(_ bytes: UnsafeBufferPointer<UInt8>) -> UnsafeBufferPointer<UInt8> {
        var lower = bytes.startIndex, upper = bytes.endIndex
        while lower < upper && bytes[lower] == 0x20 { lower += 1 }
        while upper > lower && bytes[upper - 1] == 0x20 { upper -= 1 }
        return UnsafeBufferPointer(rebasing: bytes[lower..<upper])
    }
}
