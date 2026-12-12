import Foundation

/// Produces the normalized display text every importer must emit:
/// paragraphs separated by a single "\n", no leading/trailing whitespace per paragraph
/// (full-width indentation included), no empty paragraphs, every run of horizontal
/// whitespace collapsed to one U+0020, control characters / BOM / zero-width space / soft
/// hyphen removed, NFC.
///
/// A soft hyphen (U+00AD) only marks where a word may break at a line's end, which the reader
/// lays out itself; dropped here, every format's text holds whole words for search and the
/// voices.
public enum TextNormalizer {
    /// Normalizes raw text; any line break in `raw` ends a paragraph.
    public static func normalize(_ raw: String) -> String {
        normalize(paragraphs: CollectionOfOne(raw))
    }

    /// Normalizes raw paragraphs and joins them. An element that itself contains
    /// line breaks contributes several paragraphs.
    public static func normalize<S: Sequence>(paragraphs: S) -> String where S.Element: StringProtocol {
        var machine = Machine(tracksOffsets: false)
        for paragraph in paragraphs {
            machine.feed(paragraph.unicodeScalars)
            machine.endParagraph()
        }
        return String(machine.output).precomposedStringWithCanonicalMapping
    }

    /// Normalizes a single-line string such as a title: line breaks count as spaces.
    public static func normalizeLine(_ raw: String) -> String {
        var machine = Machine(tracksOffsets: false, lineBreaksAreSpaces: true)
        machine.feed(raw.unicodeScalars)
        return String(machine.output).precomposedStringWithCanonicalMapping
    }

    /// Like `normalize(_:)`, and also remembers where each UTF-16 offset of `raw` ended up,
    /// so style runs and attachment offsets measured on the raw text can be carried over.
    public static func normalizeWithOffsets(_ raw: String) -> NormalizedText {
        var machine = Machine(tracksOffsets: true)
        machine.feed(raw.unicodeScalars)
        var starts = machine.finishedStartOffsets()
        var ends = machine.endOffsets

        let collapsed = String(machine.output)
        let text = collapsed.precomposedStringWithCanonicalMapping
        if !text.utf16.elementsEqual(collapsed.utf16) {
            let shift = compositionMap(from: collapsed, to: text)
            starts = starts.map { shift[$0] }
            ends = ends.map { shift[$0] }
        }
        return NormalizedText(text: text, startOffsets: starts, endOffsets: ends)
    }

    /// True if `text` is already in normalized form (compared by code unit, not canonical equivalence).
    public static func isNormalized(_ text: String) -> Bool {
        normalize(text).utf16.elementsEqual(text.utf16)
    }

    /// UTF-16 offset in `source` -> UTF-16 offset in its NFC form `composed`.
    /// Composition never crosses a grapheme cluster in practice; if it ever does, offsets are clamped.
    /// A cluster NFC leaves as long as it was maps unit for unit; in one it makes shorter or
    /// longer, the units after the first map to the cluster's end, so no offset lands inside
    /// a character the composition moved (a surrogate pair's second half among them).
    private static func compositionMap(from source: String, to composed: String) -> [Int] {
        var map: [Int] = []
        map.reserveCapacity(source.utf16.count + 1)
        var position = 0
        for character in source {
            let sourceLength = character.utf16.count
            let composedLength = character.isASCII
                ? sourceLength
                : String(character).precomposedStringWithCanonicalMapping.utf16.count
            for unit in 0..<sourceLength {
                map.append(unit == 0 || composedLength == sourceLength ? position + unit : position + composedLength)
            }
            position += composedLength
        }
        map.append(position)

        let total = composed.utf16.count
        if position != total {
            return map.indices.map { min($0, total) }
        }
        return map
    }
}

/// Result of `TextNormalizer.normalizeWithOffsets(_:)`.
public struct NormalizedText: Sendable, Equatable {
    public let text: String
    // Indexed by source UTF-16 offset, count = source length + 1.
    private let startOffsets: [Int]
    private let endOffsets: [Int]

    fileprivate init(text: String, startOffsets: [Int], endOffsets: [Int]) {
        self.text = text
        self.startOffsets = startOffsets
        self.endOffsets = endOffsets
    }

    /// UTF-16 length of the raw source.
    public var sourceLength: Int { startOffsets.count - 1 }

    /// Offset in `text` of the first kept character at or after `sourceOffset`
    /// (the end of `text` if nothing after it was kept). Out-of-range input is clamped.
    public func offset(forSourceOffset sourceOffset: Int) -> Int {
        startOffsets[min(max(sourceOffset, 0), sourceLength)]
    }

    /// The part of `text` that came from `sourceRange`, without the separators around it.
    /// Empty if nothing in the range was kept.
    public func range(forSourceRange sourceRange: Range<Int>) -> Range<Int> {
        let lower = offset(forSourceOffset: sourceRange.lowerBound)
        let upper = endOffsets[min(max(sourceRange.upperBound, 0), sourceLength)]
        return lower..<max(lower, upper)
    }
}

private struct Machine {
    private enum Kind { case content, space, lineBreak, ignored }

    private(set) var output = String.UnicodeScalarView()
    private var outputLength = 0
    private var paragraphHasContent = false
    private var pendingSpace = false
    private var pendingBreak = false

    private let tracksOffsets: Bool
    private let lineBreaksAreSpaces: Bool
    // Per source UTF-16 unit: where kept text before it ends ...
    private(set) var endOffsets: [Int] = []
    // ... and where the unit itself landed, or -1 if it was dropped.
    private var startOffsets: [Int] = []

    init(tracksOffsets: Bool, lineBreaksAreSpaces: Bool = false) {
        self.tracksOffsets = tracksOffsets
        self.lineBreaksAreSpaces = lineBreaksAreSpaces
    }

    mutating func feed(_ scalars: some Sequence<Unicode.Scalar>) {
        for scalar in scalars {
            let width = scalar.value > 0xFFFF ? 2 : 1
            var kind = Self.kind(of: scalar)
            if kind == .lineBreak && lineBreaksAreSpaces { kind = .space }

            if tracksOffsets { endOffsets.append(outputLength) }
            switch kind {
            case .content:
                if !paragraphHasContent {
                    if pendingBreak { emit("\n") }
                    pendingBreak = false
                    paragraphHasContent = true
                } else if pendingSpace {
                    emit(" ")
                }
                pendingSpace = false
                if tracksOffsets { startOffsets.append(outputLength) }
                output.append(scalar)
                outputLength += width
                if tracksOffsets && width == 2 {
                    endOffsets.append(outputLength - 1)
                    startOffsets.append(outputLength - 1)
                }
                continue
            case .space:
                if paragraphHasContent { pendingSpace = true }
            case .lineBreak:
                endParagraph()
            case .ignored:
                break
            }
            if tracksOffsets {
                startOffsets.append(-1)
                if width == 2 {
                    endOffsets.append(outputLength)
                    startOffsets.append(-1)
                }
            }
        }
    }

    mutating func endParagraph() {
        if paragraphHasContent { pendingBreak = true }
        paragraphHasContent = false
        pendingSpace = false
    }

    /// Start offsets with dropped units resolved to the next kept character.
    mutating func finishedStartOffsets() -> [Int] {
        endOffsets.append(outputLength)
        var starts = startOffsets
        starts.append(outputLength)
        var next = outputLength
        for index in starts.indices.reversed() {
            if starts[index] < 0 { starts[index] = next } else { next = starts[index] }
        }
        return starts
    }

    private mutating func emit(_ scalar: Unicode.Scalar) {
        output.append(scalar)
        outputLength += 1
    }

    private static func kind(of scalar: Unicode.Scalar) -> Kind {
        switch scalar.value {
        case 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029:
            return .lineBreak
        case 0x09, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000:
            return .space
        case 0x00...0x1F, 0x7F...0x9F, 0xAD, 0x200B, 0xFEFF:
            return .ignored
        default:
            return .content
        }
    }
}
