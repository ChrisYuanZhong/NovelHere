import Foundation

extension ChapterContent.StyleRun.Kind {
    /// `alignment`, `noIndent` and `block`: kinds that cover whole paragraphs.
    public var isParagraphKind: Bool {
        switch self {
        case .alignment, .noIndent, .block: true
        case .heading, .emphasis, .strong, .bold, .italic, .color, .textScale, .underline, .strikethrough, .superscript,
             .subscript:
            false
        }
    }
}

extension ChapterContent.StyleRun {
    /// The runs as a chapter stores them: empty ones dropped, paragraph kinds extended to the
    /// whole paragraphs of `text` they touch, then sorted by start, an enclosing run before
    /// the runs inside it. `text` is normalized display text (paragraphs end at "\n").
    public static func stored(_ runs: [ChapterContent.StyleRun], in text: String) -> [ChapterContent.StyleRun] {
        let units = Array(text.utf16)
        let newline: UInt16 = 0x0A
        func paragraphStart(_ offset: Int) -> Int {
            var index = min(max(offset, 0), units.count)
            while index > 0, units[index - 1] != newline { index -= 1 }
            return index
        }
        func paragraphEnd(_ offset: Int) -> Int {
            var index = min(max(offset, 0), units.count)
            while index < units.count, units[index] != newline { index += 1 }
            return index
        }
        return runs
            .compactMap { run -> ChapterContent.StyleRun? in
                let lower = max(run.range.lowerBound, 0)
                let upper = min(run.range.upperBound, units.count)
                guard lower < upper else { return nil }
                guard run.kind.isParagraphKind else { return ChapterContent.StyleRun(range: lower..<upper, kind: run.kind) }
                // The paragraph of the first character, to the end of the paragraph of the last.
                return ChapterContent.StyleRun(range: paragraphStart(lower)..<paragraphEnd(upper - 1), kind: run.kind)
            }
            .sorted { a, b in
                a.range.lowerBound != b.range.lowerBound
                    ? a.range.lowerBound < b.range.lowerBound
                    : a.range.upperBound > b.range.upperBound
            }
    }
}

/// Builds one chapter of the internal model from text appended piece by piece, for the
/// importers whose formats are not HTML (FB2, DOCX, RTF, Markdown, PDF). As in the EPUB
/// converter, offsets are measured on the raw text as it is appended and carried over to
/// the normalized text (`TextNormalizer.normalizeWithOffsets`) by `finish()`.
///
/// Every line break ends a paragraph; whitespace runs collapse and paragraphs are trimmed
/// when the text is normalized, so callers append text as the source has it.
public struct ChapterTextBuilder: Sendable {
    /// What `finish()` returns.
    public struct Chapter: Sendable, Equatable {
        /// Normalized display text.
        public var text: String
        /// As `ChapterContent.StyleRun.stored(_:in:)` leaves them.
        public var styleRuns: [ChapterContent.StyleRun]
        public var attachments: [ChapterContent.Attachment]
        /// Anchor id -> UTF-16 offset in `text` of the first character at or after it; the
        /// first anchor of a name wins.
        public var anchors: [String: Int]
    }

    private var raw = String.UnicodeScalarView()
    /// UTF-16 length of the raw text so far: the offset the next appended character gets,
    /// what `addRun(_:from:)` takes.
    public private(set) var rawLength = 0
    private var endsWithBreak = true
    /// Something other than whitespace has been appended.
    public private(set) var hasContent = false
    private var runs: [ChapterContent.StyleRun] = []
    private var images: [(offset: Int, resource: String, alt: String?)] = []
    private var anchors: [(id: String, offset: Int)] = []

    public init() {}

    /// Appends text as the source has it. Line breaks end paragraphs; U+FFFC, reserved for
    /// attachments, is dropped.
    public mutating func append(_ text: String) {
        for scalar in text.unicodeScalars where scalar != "\u{FFFC}" {
            append(scalar)
        }
    }

    /// Ends the paragraph being written; nothing when none is (no empty paragraph is made).
    public mutating func breakParagraph() {
        if !endsWithBreak { append("\n" as Unicode.Scalar) }
    }

    /// An image at the current place: one U+FFFC in the text. `resourceName` is what the
    /// book's `resource(named:)` takes.
    public mutating func appendAttachment(resourceName: String, altText: String? = nil) {
        let alt = altText.map(TextNormalizer.normalizeLine).flatMap { $0.isEmpty ? nil : $0 }
        images.append((rawLength, resourceName, alt))
        append("\u{FFFC}" as Unicode.Scalar)
    }

    /// Marks `kind` from `start` (an earlier `rawLength`) to the end so far.
    public mutating func addRun(_ kind: ChapterContent.StyleRun.Kind, from start: Int) {
        addRun(kind, range: start..<rawLength)
    }

    /// Marks `kind` over a range of the raw text. Empty ranges are dropped.
    public mutating func addRun(_ kind: ChapterContent.StyleRun.Kind, range: Range<Int>) {
        guard !range.isEmpty else { return }
        runs.append(ChapterContent.StyleRun(range: range, kind: kind))
    }

    /// An anchor (what a table of contents or a link points at) at the current place.
    public mutating func addAnchor(_ id: String) {
        guard !id.isEmpty else { return }
        anchors.append((id, rawLength))
    }

    /// The normalized chapter.
    public func finish() -> Chapter {
        let normalized = TextNormalizer.normalizeWithOffsets(String(raw))
        let mapped = runs.map { ChapterContent.StyleRun(range: normalized.range(forSourceRange: $0.range), kind: $0.kind) }
        let attachments = images.map {
            ChapterContent.Attachment(
                utf16Offset: normalized.offset(forSourceOffset: $0.offset), resourceName: $0.resource, altText: $0.alt)
        }
        var anchorOffsets: [String: Int] = [:]
        for anchor in anchors where anchorOffsets[anchor.id] == nil {
            anchorOffsets[anchor.id] = normalized.offset(forSourceOffset: anchor.offset)
        }
        return Chapter(
            text: normalized.text, styleRuns: ChapterContent.StyleRun.stored(mapped, in: normalized.text),
            attachments: attachments, anchors: anchorOffsets)
    }

    private mutating func append(_ scalar: Unicode.Scalar) {
        raw.append(scalar)
        rawLength += scalar.value > 0xFFFF ? 2 : 1
        endsWithBreak = scalar == "\n"
        if !hasContent, !scalar.properties.isWhitespace { hasContent = true }
    }
}
