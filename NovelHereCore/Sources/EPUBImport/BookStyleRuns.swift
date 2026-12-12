import Foundation
import CoreModel

/// Turns a document's styled stretches into style runs (decision 70).
///
/// Only what differs from the document's own body text is kept: the reference color, size,
/// weight and slant are the ones most of its characters outside headings have (the body's,
/// in a document with no such text), so a book that sets all its paragraphs in #333 at 1.1em
/// gets no runs for them, and one whose body is bold or italic gets no bold or italic. The
/// weight leaves out the text of strong elements and the slant that of emphasis elements,
/// which the reader sets bold or slanted whatever the book's formatting shows: a chapter
/// that is mostly an `<i>` letter keeps the italic its classes give the rest.
///
/// A run follows the text in order and lasts as long as the text keeps its kind: across the
/// spaces and paragraph breaks inside a styled element, and not across those outside it, as
/// CSS draws them. So there are never runs per character, and two red words with a black
/// space between them stay two runs.
struct BookStyleRuns {
    let textStyles: [TextStyle]
    let segments: [(start: Int, style: Int, afterSpace: Bool)]
    let decorations: [BlockDecoration]
    let rawLength: Int
    let bodyStyle: TextStyle?

    /// A block holding this share of the document's characters is its layout (a wrapper
    /// with a margin or a tint), not something set off from it.
    static let layoutShare = 0.9

    private typealias Kind = ChapterContent.StyleRun.Kind

    /// A stretch of one style in the normalized text.
    private struct Stretch {
        /// The text it holds, without the spaces and breaks around it.
        var range: Range<Int>
        var style: TextStyle
        /// Characters other than spaces, breaks and images.
        var characters = 0
    }

    /// The runs of the book's formatting, with `structure` (the converter's heading, emphasis
    /// and strong runs, which are the elements' whatever the styles say) among them.
    func runs(in normalized: NormalizedText, structure: [ChapterContent.StyleRun]) -> [ChapterContent.StyleRun] {
        var stretches: [Stretch] = []
        for (index, segment) in segments.enumerated() {
            let end = index + 1 < segments.count ? segments[index + 1].start : rawLength
            guard segment.start < end, textStyles.indices.contains(segment.style) else { continue }
            let range = normalized.range(forSourceRange: segment.start..<end)
            // Up to where the next text starts: empty for a stretch of spaces and breaks only.
            // The normalizer files the space such a run collapses to under the next text, but
            // CSS draws it in the style of the run's first space; so a stretch that starts the
            // run counts (it ends the runs whose kind it lacks), and one inside it does not.
            let reachesText = range.lowerBound < max(range.upperBound, normalized.offset(forSourceOffset: end))
            if reachesText || !segment.afterSpace {
                stretches.append(Stretch(range: range, style: textStyles[segment.style]))
            }
        }
        let blocks = decorations.map { normalized.range(forSourceRange: $0.rawRange) }
        var boundaries: [Int] = []
        boundaries.reserveCapacity(2 * (stretches.count + blocks.count))
        for range in stretches.map(\.range) + blocks {
            boundaries.append(range.lowerBound)
            boundaries.append(range.upperBound)
        }
        let counts = TextCounts(normalized.text, at: boundaries)
        for index in stretches.indices {
            stretches[index].characters = counts.characters(in: stretches[index].range)
        }

        // The reference: what most of the body text looks like.
        var colors: [UInt32: Int] = [:], sizes: [Double: Int] = [:], insets: [Double: Int] = [:]
        var weights: [Int: Int] = [:]
        var indented = 0, flush = 0, bodyCharacters = 0, slantJudged = 0, slanted = 0
        for stretch in stretches where stretch.characters > 0 && !stretch.style.inHeading {
            let style = stretch.style, count = stretch.characters
            bodyCharacters += count
            colors[style.color.sortKey, default: 0] += count
            sizes[style.fontSize, default: 0] += count
            insets[style.inset, default: 0] += count
            // The reader sets strong bold and emphasis slanted whatever the book's formatting
            // shows, so their text does not say how heavy or slanted the body is.
            if !style.inStrong { weights[style.fontWeight, default: 0] += count }
            if !style.inEmphasis {
                slantJudged += count
                if style.italic { slanted += count }
            }
            if Self.trailingOrCentered(style.alignment) == nil {
                if style.indented { indented += count } else { flush += count }
            }
        }
        func mostCommon<Key: Comparable>(_ counts: [Key: Int]) -> Key? {
            // Ties go to the smaller key, so the result never depends on dictionary order.
            counts.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key
        }
        let hasBody = bodyCharacters > 0
        let referenceColor = (hasBody ? mostCommon(colors).map(CSSColor.init(sortKey:)) : nil) ?? bodyStyle?.color ?? .black
        let referenceSize = (hasBody ? mostCommon(sizes) : nil) ?? bodyStyle?.fontSize ?? CSSCascade.mediumFontSize
        let referenceInset = (hasBody ? mostCommon(insets) : nil) ?? 0
        let indentsParagraphs = hasBody ? indented > flush : bodyStyle?.indented ?? false
        let reference = Reference(
            color: referenceColor, size: referenceSize,
            isBold: (mostCommon(weights) ?? bodyStyle?.fontWeight ?? 400) >= Self.boldWeight,
            isItalic: slantJudged > 0 ? 2 * slanted > slantJudged : bodyStyle?.italic ?? false)

        // Text kinds, following the stretches.
        var textRuns: [ChapterContent.StyleRun] = []
        var open: [(kind: Kind, range: Range<Int>)] = []
        for stretch in stretches {
            let kinds = textKinds(of: stretch.style, reference: reference)
            open.removeAll { run in
                guard !kinds.contains(run.kind) else { return false }
                textRuns.append(ChapterContent.StyleRun(range: run.range, kind: run.kind))
                return true
            }
            guard stretch.characters > 0 else { continue }
            for kind in kinds {
                if let index = open.firstIndex(where: { $0.kind == kind }) {
                    open[index].range = open[index].range.lowerBound..<stretch.range.upperBound
                } else {
                    open.append((kind, stretch.range))
                }
            }
        }
        textRuns += open.map { ChapterContent.StyleRun(range: $0.range, kind: $0.kind) }

        // Paragraph kinds, per paragraph that holds text.
        var paragraphRuns: [ChapterContent.StyleRun] = []
        for stretch in stretches where stretch.characters > 0 {
            let style = stretch.style
            let alignment = Self.trailingOrCentered(style.alignment)
            if let alignment {
                paragraphRuns.append(ChapterContent.StyleRun(range: stretch.range, kind: .alignment(alignment)))
            }
            if !style.inHeading, alignment != nil || (indentsParagraphs && !style.indented) {
                paragraphRuns.append(ChapterContent.StyleRun(range: stretch.range, kind: .noIndent))
            }
        }
        for (decoration, range) in zip(decorations, blocks) {
            let characters = counts.characters(in: range)
            guard characters > 0 else { continue }
            if !decoration.isQuotation, Double(characters) >= Self.layoutShare * Double(counts.totalCharacters) { continue }
            if decoration.byInset, decoration.inset - referenceInset < 1.5 * decoration.fontSize { continue }
            paragraphRuns.append(ChapterContent.StyleRun(
                range: range, kind: .block(decoration.kind, accent: decoration.accent?.readerColor)))
        }
        // Paragraph kinds cover whole paragraphs, and runs in neighboring paragraphs join.
        // `stored` is handed the text up to the end of the last paragraph they touch, which is
        // all of it that it reads: usually a heading's few characters. It reads each run's
        // paragraph, so the runs of one kind within a paragraph (one per stretch) are one run
        // first: a long paragraph of many stretches is read once, not once per stretch.
        var paragraphs: [ChapterContent.StyleRun] = []
        if let last = paragraphRuns.map(\.range.upperBound).max() {
            paragraphs = Self.joined(ChapterContent.StyleRun.stored(
                Self.withinParagraphsJoined(paragraphRuns, counts: counts), in: counts.text(throughParagraphAt: last - 1)))
        }

        return (structure.filter { !$0.range.isEmpty } + textRuns + paragraphs).sorted { a, b in
            if a.range.lowerBound != b.range.lowerBound { return a.range.lowerBound < b.range.lowerBound }
            if a.range.upperBound != b.range.upperBound { return a.range.upperBound > b.range.upperBound }
            return a.kind.sortKey < b.kind.sortKey
        }
    }

    /// What most of the body text looks like.
    private struct Reference {
        var color: CSSColor
        var size: Double
        var isBold: Bool
        var isItalic: Bool
    }

    /// The lightest weight that is bold (CSS's semibold).
    static let boldWeight = 600

    /// The text kinds a style has against the reference. Bold and italic are the book's own:
    /// never in a heading (the reader sets headings in its own weight), and not where a
    /// strong or emphasis element already sets the text so.
    private func textKinds(of style: TextStyle, reference: Reference) -> [Kind] {
        var kinds: [Kind] = []
        if style.color != reference.color { kinds.append(.color(style.color.readerColor)) }
        if !style.inHeading, reference.size > 0, let scale = Self.scale(style.fontSize / reference.size) {
            kinds.append(.textScale(scale))
        }
        if !style.inHeading, !reference.isBold, !style.inStrong, style.fontWeight >= Self.boldWeight {
            kinds.append(.bold)
        }
        if !style.inHeading, !reference.isItalic, !style.inEmphasis, style.italic { kinds.append(.italic) }
        if style.underline { kinds.append(.underline) }
        if style.lineThrough { kinds.append(.strikethrough) }
        if style.position == .superscript { kinds.append(.superscript) }
        if style.position == .subscript { kinds.append(.subscript) }
        return kinds
    }

    /// A size ratio as stored: nil within the tolerance of the body's size, else clamped to
    /// the kept range and rounded to thousandths, so equal sizes make equal runs.
    static func scale(_ ratio: Double) -> Double? {
        guard ratio.isFinite, abs(ratio - 1) > ChapterContent.StyleRun.textScaleTolerance + 1e-9 else { return nil }
        let clamped = ratio.clamped(to: ChapterContent.StyleRun.textScaleRange)
        return (clamped * 1000).rounded() / 1000
    }

    /// Center and the trailing side are kept; leading and justified text follows the
    /// reader's justification setting. Left-to-right text is assumed.
    private static func trailingOrCentered(_ alignment: CSSKeyword) -> ChapterContent.StyleRun.ParagraphAlignment? {
        switch alignment {
        case .center: .center
        case .right, .end: .trailing
        default: nil
        }
    }

    /// Runs of one kind, in the order of their starts, that follow each other with no
    /// paragraph break between them become one. `stored` extends them to the same paragraphs
    /// as it would each of them, so what `joined` makes of them is the same.
    private static func withinParagraphsJoined(_ runs: [ChapterContent.StyleRun], counts: TextCounts) -> [ChapterContent.StyleRun] {
        var result: [ChapterContent.StyleRun] = []
        var open: [Kind: Int] = [:]
        for run in runs {
            if let index = open[run.kind] {
                let current = result[index].range
                if run.range.lowerBound >= current.lowerBound,
                   !counts.hasBreak(in: current.upperBound..<max(current.upperBound, run.range.lowerBound)) {
                    result[index].range = current.lowerBound..<max(current.upperBound, run.range.upperBound)
                    continue
                }
            }
            open[run.kind] = result.count
            result.append(run)
        }
        return result
    }

    /// Paragraph runs of one kind that overlap or lie in neighboring paragraphs (with only
    /// the break between them) become one.
    private static func joined(_ runs: [ChapterContent.StyleRun]) -> [ChapterContent.StyleRun] {
        var byKind: [Kind: [Range<Int>]] = [:]
        var order: [Kind] = []
        for run in runs {
            if byKind[run.kind] == nil { order.append(run.kind) }
            byKind[run.kind, default: []].append(run.range)
        }
        var result: [ChapterContent.StyleRun] = []
        for kind in order {
            var current: Range<Int>?
            for range in (byKind[kind] ?? []).sorted(by: { $0.lowerBound < $1.lowerBound }) {
                if let open = current, range.lowerBound <= open.upperBound + 1 {
                    current = open.lowerBound..<max(open.upperBound, range.upperBound)
                } else {
                    if let open = current { result.append(ChapterContent.StyleRun(range: open, kind: kind)) }
                    current = range
                }
            }
            if let current { result.append(ChapterContent.StyleRun(range: current, kind: kind)) }
        }
        return result
    }
}

/// How many characters of a text lie before chosen UTF-16 offsets, counted in one pass over
/// its UTF-8 bytes: the text is never copied into an array of UTF-16 units.
struct TextCounts {
    private let text: String
    private let offsets: [Int]
    /// Characters other than spaces, paragraph breaks and image placeholders, before each offset.
    private let characters: [Int]
    private(set) var totalCharacters = 0
    /// UTF-16 offsets of the paragraph breaks, and where they are in the UTF-8 bytes (empty
    /// when the text has no contiguous UTF-8).
    private let breaks: [Int]
    private let breakBytes: [Int]

    init(_ text: String, at wanted: [Int]) {
        self.text = text
        var offsets = wanted.sorted()
        var unique = 0
        for offset in offsets where unique == 0 || offsets[unique - 1] != offset {
            offsets[unique] = offset
            unique += 1
        }
        offsets.removeLast(offsets.count - unique)
        var characters = [Int](repeating: 0, count: offsets.count)
        var breaks: [Int] = []
        var breakBytes: [Int] = []

        var next = 0, position = 0, counted = 0
        func reach(_ position: Int) {
            while next < offsets.count, offsets[next] <= position {
                characters[next] = counted
                next += 1
            }
        }
        let swept = text.utf8.withContiguousStorageIfAvailable { bytes -> Bool in
            var index = 0
            while index < bytes.count {
                let byte = bytes[index]
                if byte & 0xC0 == 0x80 {
                    index += 1
                    continue
                }
                reach(position)
                switch byte {
                case 0x0A:
                    breaks.append(position)
                    breakBytes.append(index)
                case 0x20:
                    break
                case 0xEF where index + 2 < bytes.count && bytes[index + 1] == 0xBF && bytes[index + 2] == 0xBC:
                    break   // U+FFFC, an image
                default:
                    counted += 1
                }
                position += byte >= 0xF0 ? 2 : 1
                index += 1
            }
            return true
        }
        if swept == nil {
            for scalar in text.unicodeScalars {
                reach(position)
                switch scalar {
                case "\n": breaks.append(position)
                case " ", "\u{FFFC}": break
                default: counted += 1
                }
                position += scalar.value > 0xFFFF ? 2 : 1
            }
        }
        reach(Int.max)
        self.offsets = offsets
        self.characters = characters
        self.breaks = breaks
        self.breakBytes = breakBytes
        totalCharacters = counted
    }

    /// A paragraph break lies in `range` (UTF-16 offsets).
    func hasBreak(in range: Range<Int>) -> Bool {
        var low = 0, high = breaks.count
        while low < high {
            let middle = (low + high) / 2
            if breaks[middle] < range.lowerBound { low = middle + 1 } else { high = middle }
        }
        return low < breaks.count && breaks[low] < range.upperBound
    }

    /// The text from its start to the end of the paragraph holding UTF-16 offset `offset`.
    func text(throughParagraphAt offset: Int) -> String {
        var low = 0, high = breaks.count
        while low < high {
            let middle = (low + high) / 2
            if breaks[middle] < offset { low = middle + 1 } else { high = middle }
        }
        guard low < breaks.count else { return text }
        if low < breakBytes.count {
            let end = breakBytes[low]
            if let prefix = text.utf8.withContiguousStorageIfAvailable({
                String(decoding: UnsafeBufferPointer(rebasing: $0[..<end]), as: UTF8.self)
            }) {
                return prefix
            }
        }
        return String(text.utf16.prefix(breaks[low])) ?? text
    }

    private func index(of offset: Int) -> Int? {
        var low = 0, high = offsets.count
        while low < high {
            let middle = (low + high) / 2
            if offsets[middle] < offset { low = middle + 1 } else { high = middle }
        }
        return low < offsets.count && offsets[low] == offset ? low : nil
    }

    /// Characters other than spaces, breaks and images in `range`, whose bounds were asked for.
    func characters(in range: Range<Int>) -> Int {
        guard let lower = index(of: range.lowerBound), let upper = index(of: range.upperBound) else { return 0 }
        return characters[upper] - characters[lower]
    }
}

extension ChapterContent.StyleRun.Kind {
    /// A fixed order among kinds, for runs over the same range.
    fileprivate var sortKey: String {
        switch self {
        case .heading(let level): "0 \(level)"
        case .alignment(let alignment): "1 \(alignment.rawValue)"
        case .noIndent: "2"
        case .block(let kind, let accent): "3 \(kind.rawValue) \(accent.map { "\($0.red) \($0.green) \($0.blue)" } ?? "")"
        case .strong: "4"
        case .emphasis: "5"
        case .color(let color): "6 \(color.red) \(color.green) \(color.blue)"
        case .textScale(let scale): "7 \(scale)"
        case .underline: "8"
        case .strikethrough: "9"
        case .superscript: "a"
        case .subscript: "b"
        case .bold: "c"
        case .italic: "d"
        }
    }
}

extension CSSColor {
    /// One number per color, for counting colors and picking the most common in a fixed way.
    fileprivate var sortKey: UInt32 {
        UInt32(red) << 24 | UInt32(green) << 16 | UInt32(blue) << 8 | UInt32(alpha)
    }

    fileprivate init(sortKey: UInt32) {
        self.init(
            red: UInt8(truncatingIfNeeded: sortKey >> 24), green: UInt8(truncatingIfNeeded: sortKey >> 16),
            blue: UInt8(truncatingIfNeeded: sortKey >> 8), alpha: UInt8(truncatingIfNeeded: sortKey))
    }
}
