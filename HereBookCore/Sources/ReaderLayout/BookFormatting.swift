import CoreGraphics
import CoreModel
import CoreText
import Foundation

/// Sets the book's own formatting (decision 70, "Adapted to theme") in a chapter's string,
/// while `ReaderAppearance.showsBookFormatting` is on: what the importers kept beyond
/// headings, emphasis and strong (`ChapterContent.StyleRun.Kind`), fitted to the theme and
/// the appearance. The user's font, spacing, margins and heading sizes stay.
///
/// - Colors: fitted to the page (`BookColorFitting`; inside boxes, to their tints laid over
///   each other), 7:1 under Increase Contrast. Under an opaque mark (the sentence read
///   aloud, a search hit, a selection) `PageFrame` draws the text again, each color fitted
///   to that mark (`readerBookColor`), so the marks never pale the colors on the page.
/// - Bold and italic: set with strong and emphasis (`ChapterStringBuilder`), on the face in
///   use (Bold Text's weight included), so they keep the size they are in.
/// - Sizes: the body's size times the book's scale, clamped to `textScaleRange`, never in a
///   heading; the face, its emphasis and Bold Text's weight kept.
/// - Underline: CoreText's. Strikethrough: a line `PageFrame` draws through the glyphs.
/// - Superscript and subscript: `scriptScale` of the size they are in, raised to the top of
///   the line's ascent (so the line is no taller) or lowered a little below the baseline.
/// - Center and trailing alignment, no first-line indent (leading and justified follow the
///   user's justification).
/// - Quotations inset from the leading edge with a rule beside them, boxes inset on both
///   sides over a tint, their frames and rules drawn by `PageFrame` (`BlockDecoration`). In
///   a narrow column the insets and the first-line indent inside blocks are scaled down to
///   at most half the column (`ChapterText.blockScale(columnWidth:)`).
///
/// The runs come from a book, so the work they cause is bounded: every pass stops spending
/// once it has touched `workPerUnit` times the chapter's length, and blocks nest at most
/// `maximumBlockDepth` deep.
enum BookFormatting {
    typealias Kind = ChapterContent.StyleRun.Kind

    /// A super- or subscript's size, of the size it is in.
    static let scriptScale: CGFloat = 0.7
    /// A subscript is lowered at least this much, in em of the size it is in.
    static let minimumSubscriptDrop: CGFloat = 0.12
    /// Blocks nested deeper are not set off.
    static let maximumBlockDepth = 4
    /// Units a pass may touch, per unit of the chapter, plus a floor for short chapters.
    static let workPerUnit = 8
    static let workFloor = 100_000

    /// A run of the chapter, clamped to its text.
    typealias Run = (kind: Kind, range: Range<Int>)

    // MARK: - Blocks

    /// A set-off block (`Kind.block`) over whole paragraphs, merged with the blocks of the
    /// same kind and accent it touches, and where the blocks around it put it.
    struct Block: Equatable {
        let kind: ChapterContent.StyleRun.BlockKind
        let accent: ReaderColor?
        /// Whole paragraphs, "\n" included.
        var range: Range<Int>
        /// From the column's leading edge to the block's: the insets of the blocks it is in.
        var leadingOffset: CGFloat = 0
        /// From the column's trailing edge to the block's (the boxes it is in).
        var trailingOffset: CGFloat = 0
    }

    /// The blocks of `runs`, in text order (an enclosing block before the blocks in it).
    static func blocks(_ runs: [Run], paragraphs: ParagraphIndex, style: TextStyle) -> [Block] {
        var found: [Block] = []
        for run in runs {
            guard case .block(let kind, let accent) = run.kind else { continue }
            let indices = paragraphs.indices(overlapping: run.range)
            guard let first = indices.first, let last = indices.last else { continue }
            found.append(
                Block(kind: kind, accent: accent, range: paragraphs.starts[first]..<paragraphs.end(ofParagraphAt: last)))
        }
        guard !found.isEmpty else { return [] }
        found.sort(by: textOrder)
        // The same block marked twice is one.
        found = found.enumerated().compactMap { index, block in
            index > 0 && found[index - 1] == block ? nil : block
        }

        // Touching or overlapping blocks of one kind and accent in the same enclosing block
        // are one block (a quotation of several paragraphs marked paragraph by paragraph);
        // one inside another is nested. A block is never merged with one outside the block
        // it is in (a quotation ending a box, and one just after the box), or the two would
        // cross it.
        struct Sibling: Hashable {
            /// The enclosing block, by its index in `merged`; nil at the top.
            let parent: Int?
            let kind: ChapterContent.StyleRun.BlockKind
            let accent: ReaderColor?
        }
        var merged: [Block] = []
        var latest: [Sibling: Int] = [:]
        // The blocks the current one may be in, outermost first: its range as marked, and
        // where it went in `merged`.
        var enclosing: [(range: Range<Int>, merged: Int)] = []
        for block in found {
            while let outer = enclosing.last, !Self.contains(outer.range, block.range) { enclosing.removeLast() }
            let sibling = Sibling(parent: enclosing.last?.merged, kind: block.kind, accent: block.accent)
            if let index = latest[sibling], block.range.lowerBound <= merged[index].range.upperBound {
                let kept = merged[index].range
                merged[index].range = kept.lowerBound..<max(kept.upperBound, block.range.upperBound)
                enclosing.append((block.range, index))
                continue
            }
            latest[sibling] = merged.count
            enclosing.append((block.range, merged.count))
            merged.append(block)
        }
        merged.sort(by: textOrder)

        // Each block's offsets from the blocks it is in, outermost first.
        var placed: [Block] = []
        var open: [(range: Range<Int>, leading: CGFloat, trailing: CGFloat)] = []
        for var block in merged {
            while let outer = open.last, !Self.contains(outer.range, block.range) { open.removeLast() }
            guard open.count < maximumBlockDepth else { continue }
            block.leadingOffset = open.last?.leading ?? 0
            block.trailingOffset = open.last?.trailing ?? 0
            let insets = insets(of: block.kind, style: style)
            open.append((block.range, block.leadingOffset + insets.leading, block.trailingOffset + insets.trailing))
            placed.append(block)
        }
        return placed
    }

    /// `inner` lies within `outer`.
    private static func contains(_ outer: Range<Int>, _ inner: Range<Int>) -> Bool {
        outer.lowerBound <= inner.lowerBound && inner.upperBound <= outer.upperBound
    }

    /// How far a block's text is inset from the block's edges.
    static func insets(of kind: ChapterContent.StyleRun.BlockKind, style: TextStyle)
        -> (leading: CGFloat, trailing: CGFloat)
    {
        switch kind {
        case .quote: (style.quoteInset, 0)
        case .box: (style.boxInset, style.boxInset)
        }
    }

    /// By start, a longer block before a shorter one at the same start, then by kind and
    /// accent, so the order never depends on how the runs came.
    private static func textOrder(_ a: Block, _ b: Block) -> Bool {
        if a.range.lowerBound != b.range.lowerBound { return a.range.lowerBound < b.range.lowerBound }
        if a.range.upperBound != b.range.upperBound { return a.range.upperBound > b.range.upperBound }
        if a.kind != b.kind { return a.kind.rawValue < b.kind.rawValue }
        return (a.accent.map(Self.sortKey) ?? -1) < (b.accent.map(Self.sortKey) ?? -1)
    }

    private static func sortKey(_ color: ReaderColor) -> Double {
        (color.red * 256 + color.green) * 256 + color.blue
    }

    // MARK: - Characters

    /// Sets sizes, super- and subscripts, colors, underlines and strikethroughs on `text`.
    /// `headings` are sorted ranges, where sizes are not set; `boxLayers` are where the boxes
    /// lie (`layers(of:)`), whose tints the colors in them are fitted to.
    static func setCharacterKinds(
        _ runs: [Run], in text: NSMutableAttributedString, style: TextStyle, headings: [Range<Int>],
        boxLayers: [Layer]
    ) {
        var budget = max(text.length, 1) * workPerUnit + workFloor
        func spend(_ range: NSRange) -> Bool {
            budget -= range.length
            return budget >= 0
        }

        // Sizes first, so a super- or subscript is smaller than the size it is in.
        for run in runs {
            guard case .textScale(let scale) = run.kind, let size = size(for: scale, style: style) else { continue }
            for part in outside(run.range, of: headings) where spend(part) {
                resizeFonts(in: text, range: part) { font in
                    FontVariants.variant("size \(size)", of: font) { CTFontCreateCopyWithAttributes(font, size, nil, nil) }
                }
            }
        }
        for run in runs {
            let raises: Bool
            switch run.kind {
            case .superscript: raises = true
            case .subscript: raises = false
            default: continue
            }
            let range = NSRange(run.range)
            guard spend(range) else { continue }
            text.enumerateAttribute(.font, in: range) { value, subrange, _ in
                guard let value else { return }
                // `.font` holds a CTFont (a `UIFont` is one).
                let font = value as! CTFont
                let size = CTFontGetSize(font)
                let small = FontVariants.variant("script", of: font) {
                    CTFontCreateCopyWithAttributes(font, size * scriptScale, nil, nil)
                }
                // Raised so its ascent meets the line's: the line grows no taller. Lowered
                // as far as the line's descent allows, and a little more for fonts with a
                // short descent.
                let offset = raises
                    ? CTFontGetAscent(font) * (1 - scriptScale)
                    : -max(CTFontGetDescent(font) * (1 - scriptScale), size * minimumSubscriptDrop)
                text.addAttributes([.font: small, .coreTextBaselineOffset: offset], range: subrange)
            }
        }
        // By the color and the depths of boxes it lies on: a chapter has few of each.
        struct Fitting: Hashable {
            let source: ReaderColor
            let depths: [Int]
        }
        var colors: [Fitting: CGColor] = [:]
        var sources: [ReaderColor: CGColor] = [:]
        let palette = style.palette
        for run in runs {
            let range = NSRange(run.range)
            switch run.kind {
            case .color(let source):
                guard spend(range) else { continue }
                let fitting = Fitting(source: source, depths: depths(of: run.range, in: boxLayers))
                let color = colors[fitting]
                    ?? palette.fittedBookColor(
                        source, on: fitting.depths.map(palette.bookBoxTint(depth:)),
                        increasedContrast: style.increasedContrast
                    ).cgColor
                colors[fitting] = color
                text.addAttribute(.coreTextForegroundColor, value: color, range: range)
                // What a mark over the run fits again (`PageFrame.redrawBookColors`); a gray is
                // the theme's text, which reads on every mark.
                if BookColorFitting.isNeutral(source) {
                    text.removeAttribute(.readerBookColor, range: range)
                } else {
                    let marked = sources[source] ?? source.cgColor
                    sources[source] = marked
                    text.addAttribute(.readerBookColor, value: marked, range: range)
                }
            case .underline:
                guard spend(range) else { continue }
                let single = NSNumber(value: CTUnderlineStyle.single.rawValue)
                text.addAttribute(.coreTextUnderlineStyle, value: single, range: range)
            case .strikethrough:
                guard spend(range) else { continue }
                text.addAttribute(.readerStrikethrough, value: true, range: range)
            default:
                continue
            }
        }
    }

    /// The size a run of `scale` is set at: the body's times the scale, clamped to the range
    /// kept, in whole points; nil for the body's own size (or no number).
    static func size(for scale: Double, style: TextStyle) -> CGFloat? {
        guard scale.isFinite else { return nil }
        let range = ChapterContent.StyleRun.textScaleRange
        let clamped = min(max(scale, range.lowerBound), range.upperBound)
        guard abs(clamped - 1) >= ChapterContent.StyleRun.textScaleTolerance else { return nil }
        return (style.bodySize * CGFloat(clamped)).rounded()
    }

    private static func resizeFonts(in text: NSMutableAttributedString, range: NSRange, _ resized: (CTFont) -> CTFont) {
        text.enumerateAttribute(.font, in: range) { value, subrange, _ in
            guard let value else { return }
            // `.font` holds a CTFont (a `UIFont` is one).
            text.addAttribute(.font, value: resized(value as! CTFont), range: subrange)
        }
    }

    /// The parts of `range` outside the sorted `ranges`.
    static func outside(_ range: Range<Int>, of ranges: [Range<Int>]) -> [NSRange] {
        var parts: [NSRange] = []
        var start = range.lowerBound
        for other in ranges where other.upperBound > start {
            if other.lowerBound >= range.upperBound { break }
            if other.lowerBound > start { parts.append(NSRange(start..<other.lowerBound)) }
            start = max(start, other.upperBound)
            if start >= range.upperBound { break }
        }
        if start < range.upperBound { parts.append(NSRange(start..<range.upperBound)) }
        return parts
    }

    /// `range` meets one of the sorted, non-overlapping `ranges`.
    static func overlaps(_ range: Range<Int>, _ ranges: [Range<Int>]) -> Bool {
        var low = 0
        var high = ranges.count
        // The first range that ends after `range` begins.
        while low < high {
            let middle = (low + high) / 2
            if ranges[middle].upperBound <= range.lowerBound { low = middle + 1 } else { high = middle }
        }
        return low < ranges.count && ranges[low].lowerBound < range.upperBound
    }

    /// Where some of a set of ranges lie over each other, and how many.
    struct Layer: Equatable {
        let range: Range<Int>
        /// How many of the ranges cover it: 1 or more.
        let depth: Int
    }

    /// Where `ranges` lie, and how many deep: sorted, non-overlapping layers; what none of
    /// them covers is left out.
    static func layers(of ranges: [Range<Int>]) -> [Layer] {
        var edges: [(offset: Int, change: Int)] = []
        for range in ranges where !range.isEmpty {
            edges.append((range.lowerBound, 1))
            edges.append((range.upperBound, -1))
        }
        edges.sort { $0.offset < $1.offset }
        var layers: [Layer] = []
        var depth = 0
        var index = 0
        while index < edges.count {
            let offset = edges[index].offset
            while index < edges.count, edges[index].offset == offset {
                depth += edges[index].change
                index += 1
            }
            if depth > 0, index < edges.count {
                layers.append(Layer(range: offset..<edges[index].offset, depth: depth))
            }
        }
        return layers
    }

    /// The depths of the sorted `layers` that `range` lies on, ascending: 0 where some of it
    /// is under none.
    static func depths(of range: Range<Int>, in layers: [Layer]) -> [Int] {
        guard !range.isEmpty else { return [0] }
        var low = 0
        var high = layers.count
        // The first layer that ends after `range` begins.
        while low < high {
            let middle = (low + high) / 2
            if layers[middle].range.upperBound <= range.lowerBound { low = middle + 1 } else { high = middle }
        }
        var depths = Set<Int>()
        var reached = range.lowerBound
        for layer in layers[low...] {
            if layer.range.lowerBound >= range.upperBound { break }
            if layer.range.lowerBound > reached { depths.insert(0) }
            depths.insert(layer.depth)
            reached = layer.range.upperBound
            if reached >= range.upperBound { break }
        }
        if reached < range.upperBound { depths.insert(0) }
        return depths.sorted()
    }

    /// Sorted ranges, overlapping and touching ones joined.
    static func joined(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var joined: [Range<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) where !range.isEmpty {
            if let last = joined.last, range.lowerBound <= last.upperBound {
                joined[joined.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                joined.append(range)
            }
        }
        return joined
    }

    // MARK: - Paragraphs

    /// What the book changes of one paragraph's style.
    private struct ParagraphFormat: Hashable {
        var alignment: PlatformTextAlignment?
        /// Set in the book's direction (`TextStyle.isRightToLeft`), as the blocks' rules and
        /// insets and the trailing side are placed, rather than in the direction of its first
        /// letter: a quotation in Hebrew in an English book is inset on the side its rule is
        /// on, as a browser sets a paragraph in its document's direction.
        var inBooksDirection = false
        var noIndent = false
        var leading: CGFloat = 0
        var trailing: CGFloat = 0
        var spaceBefore: CGFloat = 0
        var spaceAfter: CGFloat = 0
    }

    /// The blocks as `setParagraphKinds` set them.
    struct SetBlocks {
        /// The blocks as drawn, in text order.
        let decorations: [BlockDecoration]
        /// The paragraphs the blocks inset, sorted and joined: whose insets, and first-line
        /// indent, a narrow column scales down (`ChapterText.blockScale(columnWidth:)`).
        let insetParagraphs: [Range<Int>]
        /// The most of a column one of them takes beside its text: the insets on both sides
        /// and the first-line indent, in points.
        let reach: CGFloat
    }

    /// Sets alignment, unindented paragraphs and the blocks' insets and spacing on `text`,
    /// whose paragraph styles are set (body, headings, pictures), and returns the blocks as
    /// drawn. A paragraph holding a picture alone keeps its centered style (the picture is
    /// sized for the whole column), and takes only a box's spacing.
    static func setParagraphKinds(
        _ runs: [Run], blocks: [Block], in text: NSMutableAttributedString, style: TextStyle,
        paragraphs: ParagraphIndex, pictureParagraphs: Set<Int>
    ) -> SetBlocks {
        var budget = max(paragraphs.starts.count, 1) * workPerUnit + workFloor
        var formats: [Int: ParagraphFormat] = [:]
        func each(_ range: Range<Int>, _ change: (inout ParagraphFormat) -> Void) {
            let indices = paragraphs.indices(overlapping: range)
            budget -= indices.count
            guard budget >= 0 else { return }
            for index in indices { change(&formats[index, default: ParagraphFormat()]) }
        }
        for run in runs {
            switch run.kind {
            case .alignment(.center):
                each(run.range) { $0.alignment = .center }
            case .alignment(.trailing):
                let trailing: PlatformTextAlignment = style.isRightToLeft ? .left : .right
                each(run.range) { format in
                    format.alignment = trailing
                    format.inBooksDirection = true
                }
            case .noIndent:
                each(run.range) { $0.noIndent = true }
            default:
                continue
            }
        }
        for block in blocks {
            let insets = insets(of: block.kind, style: style)
            each(block.range) { format in
                format.leading += insets.leading
                format.trailing += insets.trailing
                format.inBooksDirection = true
            }
            guard block.kind == .box else { continue }
            let indices = paragraphs.indices(overlapping: block.range)
            if let first = indices.first { formats[first, default: ParagraphFormat()].spaceBefore += style.boxPadding }
            if let last = indices.last { formats[last, default: ParagraphFormat()].spaceAfter += style.boxPadding }
        }

        struct Made: Hashable {
            let base: ObjectIdentifier
            let format: ParagraphFormat
            let isPicture: Bool
        }
        var made: [Made: PlatformParagraphStyle] = [:]
        var inset: [Range<Int>] = []
        var reach: CGFloat = 0
        for (index, format) in formats {
            let start = paragraphs.starts[index]
            let end = paragraphs.end(ofParagraphAt: index)
            guard start < end,
                let base = text.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? PlatformParagraphStyle
            else { continue }
            let isPicture = pictureParagraphs.contains(start)
            let key = Made(base: ObjectIdentifier(base), format: format, isPicture: isPicture)
            let paragraphStyle = made[key]
                ?? Self.paragraphStyle(base, format: format, isPicture: isPicture, isRightToLeft: style.isRightToLeft)
            made[key] = paragraphStyle
            text.addAttribute(.paragraphStyle, value: paragraphStyle, range: NSRange(start..<end))
            if !isPicture, format.leading > 0 || format.trailing > 0 {
                inset.append(start..<end)
                let leading = max(paragraphStyle.firstLineHeadIndent, paragraphStyle.headIndent)
                reach = max(reach, leading - min(paragraphStyle.tailIndent, 0))
            }
        }

        let palette = style.palette
        func rule(_ accent: ReaderColor?) -> CGColor {
            palette.bookRuleColor(accent: accent, increasedContrast: style.increasedContrast).cgColor
        }
        let fill = palette.bookBoxFill
        let tint = CGColor(srgbRed: fill.color.red, green: fill.color.green, blue: fill.color.blue, alpha: fill.opacity)
        let decorations = blocks.map { block in
            let kind: BlockDecoration.Kind
            switch block.kind {
            case .quote: kind = .quote(rule: rule(block.accent))
            case .box: kind = .box(fill: tint, frame: block.accent.map(rule))
            }
            return BlockDecoration(
                kind: kind, range: block.range, leadingOffset: block.leadingOffset, trailingOffset: block.trailingOffset)
        }
        return SetBlocks(decorations: decorations, insetParagraphs: joined(inset), reach: reach)
    }

    /// `style` with its insets and first-line indent at `scale` (a block's paragraph in a
    /// narrow column, `ChapterText.blockScale(columnWidth:)`).
    static func scaled(_ style: PlatformParagraphStyle, by scale: CGFloat) -> PlatformParagraphStyle {
        // A copy of an `NSParagraphStyle` is one.
        let scaled = style.mutableCopy() as! PlatformMutableParagraphStyle
        scaled.firstLineHeadIndent = style.firstLineHeadIndent * scale
        scaled.headIndent = style.headIndent * scale
        // From the trailing edge when 0 or less (the reader's own); a width otherwise.
        if style.tailIndent < 0 { scaled.tailIndent = style.tailIndent * scale }
        // An immutable copy: the layout's string is read from several threads.
        return scaled.copy() as? PlatformParagraphStyle ?? scaled
    }

    private static func paragraphStyle(
        _ base: PlatformParagraphStyle, format: ParagraphFormat, isPicture: Bool, isRightToLeft: Bool
    ) -> PlatformParagraphStyle {
        // A copy of an `NSParagraphStyle` is one.
        let style = base.mutableCopy() as! PlatformMutableParagraphStyle
        if !isPicture {
            let unindented = format.noIndent || format.alignment != nil
            if let alignment = format.alignment { style.alignment = alignment }
            if format.inBooksDirection { style.baseWritingDirection = isRightToLeft ? .rightToLeft : .leftToRight }
            style.firstLineHeadIndent = (unindented ? style.headIndent : style.firstLineHeadIndent) + format.leading
            style.headIndent += format.leading
            if format.trailing > 0 { style.tailIndent = min(style.tailIndent, 0) - format.trailing }
        }
        style.paragraphSpacingBefore += format.spaceBefore
        style.paragraphSpacing += format.spaceAfter
        // An immutable copy: the chapter's string is read from several threads.
        return style.copy() as? PlatformParagraphStyle ?? style
    }
}

/// A set-off block of the book's as the reader draws it behind its text (`PageFrame`): a
/// quotation's rule beside its leading edge, or a box's tinted background with its frame.
/// The colors are fitted to the theme (`ReaderPalette.bookRuleColor`, `bookBoxFill`).
///
/// Immutable; its colors are `CGColor`s, which are immutable too, so a chapter's blocks are
/// shared between threads as its string is.
struct BlockDecoration: @unchecked Sendable {
    enum Kind {
        case quote(rule: CGColor)
        /// The tint is translucent, so a picture page shows through it.
        case box(fill: CGColor, frame: CGColor?)
    }

    let kind: Kind
    /// Whole paragraphs, "\n" included.
    let range: Range<Int>
    /// From the column's leading edge to the block's: the insets of the blocks it is in.
    let leadingOffset: CGFloat
    /// From the column's trailing edge to the block's.
    let trailingOffset: CGFloat
}
