import CoreGraphics
import CoreModel
import CoreText
import Foundation

/// A generated cover (PLAN decision 117) set in a box, in the box's units from its top left,
/// and its drawing. The box is the panel: 2:3 where the cover is shown whole, a row's box
/// where it fills one. Every measure is a share of the box's width, so the cover scales
/// with its box, at any text size (no Dynamic Type inside it).
///
/// - A thin frame inset from the edge, and inside it a column 76% of the width.
/// - The title, as large as fits: the largest size of a short list at which it breaks only
///   between words and its lines fit the column's height, in as few lines as fit, made as
///   even as can be ("Alice's / Adventures in / Wonderland"; of lines alike, the longer
///   first, so a title breaks alike in every box). Lines break where the system's line
///   breaking allows (UAX #14 with its dictionaries: Chinese and Japanese between characters
///   but not before closing or after opening punctuation, Thai between words) and, in
///   Chinese, Japanese and Korean, between the words the system finds ("朱自清 / 散文两篇",
///   not "朱自清散 / 文两篇"); never at a name's middle dot. Inside such a word, or after a
///   hyphen, dash or slash, only when the words don't fit whole two sizes down. A title too
///   long even at the smallest size ends, at a word, with an ellipsis; a word wider than the
///   column at that size is the only one cut. A title of a character or two ("Q", "雪") is
///   set larger, as the cover's subject.
/// - A short rule, then the author, smaller (the title at least 1.3 times its size), on at
///   most two lines, set the same way; with no author, the title alone.
/// - The block centered a little above the middle.
///
/// The hairlines are at least a pixel wide and lie on the pixel grid, so they stay sharp in
/// a 30-point mini player; the text there is too small to read and stays a clean texture
/// (the title is beside it).
///
/// Its cost grows with the text's length, which `GeneratedCover` bounds: a few
/// milliseconds for the longest title, a fraction of one for most.
nonisolated struct GeneratedCoverLayout {
    /// A line of text and where its baseline starts, from the box's top left.
    struct Line {
        let line: CTLine
        let origin: CGPoint
        /// Without trailing white space.
        let width: CGFloat
        /// What it says, an ellipsis included.
        let text: String
    }

    /// The type for a face, a role and a size, in points (`GeneratedCoverFonts.system` in the
    /// app).
    typealias Fonts = (GeneratedCover.Face, Role, CGFloat) -> CTFont

    enum Role {
        case title
        case author
    }

    /// The measures, as shares of the box's width (those of the classics made for the
    /// screenshots, which generated covers sit beside).
    enum Measure {
        static let frameInset: CGFloat = 0.06
        static let hairline: CGFloat = 0.005
        /// The text column's width; its top and bottom are this far inside the frame.
        static let column: CGFloat = 0.76
        static let columnPadding: CGFloat = 0.07
        /// The title's sizes: the largest first, each 6% smaller, down to the smallest.
        static func titleSizes(_ face: GeneratedCover.Face) -> (largest: CGFloat, smallest: CGFloat) {
            face == .serif ? (0.127, 0.055) : (0.17, 0.06)
        }

        /// A short title ("Q", "雪", "🌙") starts larger than `titleSizes`' largest: as large
        /// as makes its line this wide, up to `shortTitleLargest`, so it is the cover's subject,
        /// not a mark in an empty panel. ("Emma" and "一年" are this wide already.)
        static let shortTitleWidth: CGFloat = 0.3
        static let shortTitleLargest: CGFloat = 0.25

        static func authorSizes(_ face: GeneratedCover.Face) -> (largest: CGFloat, smallest: CGFloat) {
            face == .serif ? (0.067, 0.05) : (0.08, 0.055)
        }

        /// The title is at least this many times the author's size: when the title must be
        /// small (a long title, one long word), the author is set smaller too.
        static let titleOverAuthor: CGFloat = 1.3

        /// Baseline to baseline, as a share of the type's size.
        static func lineAdvance(_ face: GeneratedCover.Face) -> CGFloat { face == .serif ? 1.15 : 1.3 }
        static let authorLines = 2
        static let ruleLength: CGFloat = 0.167
        /// From the title's last baseline to the rule, and from the rule to the top of the
        /// author's first line.
        static let ruleAbove: CGFloat = 0.1
        static let ruleBelow: CGFloat = 0.075
        /// The block's center, as a share of the box's height.
        static let center: CGFloat = 0.47
        static let frameOpacity: CGFloat = 0.55
        static let ruleOpacity: CGFloat = 0.8
    }

    let size: CGSize
    let cover: GeneratedCover
    /// The frame's path, the middle of its line.
    let frame: CGPath
    let hairline: CGFloat
    let title: [Line]
    let rule: CGRect?
    let author: [Line]
    /// The sizes the title and the author were set at (nil for no text).
    let titleSize: CGFloat?
    let authorSize: CGFloat?
    /// A word was cut at a line's end: one wider than the column even at the smallest size.
    let cutsAWord: Bool
    /// The text ends with an ellipsis: it was too long even at the smallest size.
    let isTruncated: Bool

    /// - Parameters:
    ///   - pixelScale: pixels per unit of `size` (the screen's scale in the app, 1 for a
    ///     picture made in pixels), for the hairlines.
    ///   - cornerRadius: the corner the box is clipped to; the frame's corners follow it.
    init(
        cover: GeneratedCover, size: CGSize, pixelScale: CGFloat = 1, cornerRadius: CGFloat = 0,
        fonts: @escaping Fonts
    ) {
        self.size = size
        self.cover = cover
        let width = size.width
        let pixel = 1 / max(pixelScale, 1)
        let face = cover.face

        // The frame: at least a pixel wide, on the grid.
        let hairline = max((width * Measure.hairline / pixel).rounded(), 1) * pixel
        self.hairline = hairline
        let inset = Self.onGrid(width * Measure.frameInset, pixel: pixel, line: hairline)
        let frameRect = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
        let frameCorner = min(max(cornerRadius - inset, 0), min(frameRect.width, frameRect.height) / 2)
        frame = CGPath(roundedRect: frameRect, cornerWidth: frameCorner, cornerHeight: frameCorner, transform: nil)

        let column = width * Measure.column
        let columnPadding = inset + width * Measure.columnPadding
        let columnHeight = max(size.height - 2 * columnPadding, 0)
        let ruleAbove = width * Measure.ruleAbove
        let ruleBelow = width * Measure.ruleBelow
        let advance = Measure.lineAdvance(face)
        let titleText = CoverText(cover.title)
        let authorText = cover.author.map(CoverText.init)
        let titleSizes = Measure.titleSizes(face)
        let authorSizes = Measure.authorSizes(face)
        let titleFont = { fonts(face, .title, $0) }
        let authorFont = { fonts(face, .author, $0) }
        // The title's sizes, from a short title's larger one. Each is set once, when first
        // needed, for both fittings below.
        let smallestTitle = titleSizes.smallest * width
        var titleSized = SizedText(
            titleText, sizes: Self.sizes(from: titleSizes.largest * width, to: smallestTitle), font: titleFont)
        if let larger = Self.shortTitleSize(of: titleSized, width: width) {
            titleSized = SizedText(titleText, sizes: Self.sizes(from: larger, to: smallestTitle), font: titleFont)
        }

        // The author at most `largest` (and on at most two lines).
        func fitAuthor(atMost largest: CGFloat) -> TextBlock? {
            authorText.flatMap {
                let sizes = Self.sizes(
                    from: min(authorSizes.largest * width, largest), to: min(authorSizes.smallest * width, largest))
                return TextBlock.fit(
                    SizedText($0, sizes: sizes, font: authorFont), advance: advance, width: column,
                    maxHeight: .infinity, maxLines: Measure.authorLines)
            }
        }
        // From the title's last baseline to the author's last line's bottom.
        func authorShare(_ author: TextBlock?) -> CGFloat {
            author.map { ruleAbove + hairline + ruleBelow + $0.height } ?? 0
        }
        // The title in the height the author leaves.
        func fitTitle(above author: TextBlock?) -> TextBlock? {
            TextBlock.fit(
                titleSized, advance: advance, width: column, maxHeight: max(columnHeight - authorShare(author), 0),
                maxLines: nil)
        }
        // The author's room first, then the title takes what is left; a title too small
        // beside the author sets the author smaller and is set again in the room that frees.
        var authorBlock = fitAuthor(atMost: .infinity)
        var titleBlock = fitTitle(above: authorBlock)
        if let set = titleBlock, let author = authorBlock, set.size < author.size * Measure.titleOverAuthor {
            authorBlock = fitAuthor(atMost: set.size / Measure.titleOverAuthor)
            titleBlock = fitTitle(above: authorBlock)
        }
        let authorShare = authorShare(authorBlock)

        // The block, centered a little above the middle, kept inside the column.
        let blockHeight: CGFloat =
            switch (titleBlock, authorBlock) {
            case (let title?, _?): title.height - title.bottom + authorShare
            case (let title?, nil): title.height
            case (nil, let author?): author.height
            case (nil, nil): 0
            }
        let lowest = max(size.height - columnPadding - blockHeight, columnPadding)
        var y = min(max(size.height * Measure.center - blockHeight / 2, columnPadding), lowest)
        let middle = width / 2

        title = titleBlock?.placed(top: y, middle: middle) ?? []
        if let titleBlock, authorBlock != nil {
            // The rule's middle on the grid, under the last baseline.
            let lastBaseline = y + titleBlock.height - titleBlock.bottom
            let ruleMiddle = Self.onGrid(lastBaseline + ruleAbove + hairline / 2, pixel: pixel, line: hairline)
            let ruleLength = Self.onGrid(width * Measure.ruleLength, pixel: pixel, line: 0)
            rule = CGRect(
                x: Self.onGrid(middle - ruleLength / 2, pixel: pixel, line: 0), y: ruleMiddle - hairline / 2,
                width: ruleLength, height: hairline)
            y = ruleMiddle + hairline / 2 + ruleBelow
        } else {
            rule = nil
        }
        author = authorBlock?.placed(top: y, middle: middle) ?? []
        titleSize = titleBlock?.size
        authorSize = authorBlock?.size
        cutsAWord = (titleBlock?.cutsAWord ?? false) || (authorBlock?.cutsAWord ?? false)
        isTruncated = (titleBlock?.isTruncated ?? false) || (authorBlock?.isTruncated ?? false)
    }

    /// Draws the cover over the whole box, in a context whose origin is the box's top left
    /// with y going down (UIKit's, a SwiftUI canvas's).
    func draw(in context: CGContext) {
        let ink = Self.cgColor(GeneratedCover.ink)
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(Self.cgColor(cover.color))
        context.fill(CGRect(origin: .zero, size: size))
        context.addPath(frame)
        context.setStrokeColor(ink.copy(alpha: Measure.frameOpacity) ?? ink)
        context.setLineWidth(hairline)
        context.strokePath()
        if let rule {
            context.setFillColor(ink.copy(alpha: Measure.ruleOpacity) ?? ink)
            context.fill(rule)
        }
        // Core Text draws up from the baseline: flipped for it.
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        for line in title + author {
            context.textPosition = CGPoint(x: line.origin.x, y: size.height - line.origin.y)
            CTLineDraw(line.line, context)
        }
    }

    // MARK: - Measures

    /// The sizes tried, largest first: each 6% smaller than the one before, then the smallest.
    static func sizes(from largest: CGFloat, to smallest: CGFloat) -> [CGFloat] {
        guard largest > smallest, smallest > 0 else { return [max(largest, 0.01)] }
        var sizes: [CGFloat] = []
        var size = largest
        while size > smallest {
            sizes.append(size)
            size *= 0.94
        }
        sizes.append(smallest)
        return sizes
    }

    /// A short title's largest size: the one at which its line is `Measure.shortTitleWidth`
    /// of the box wide (up to `Measure.shortTitleLargest`), when that is larger than `text`'s
    /// largest; else nil.
    fileprivate static func shortTitleSize(of text: SizedText, width: CGFloat) -> CGFloat? {
        guard let largest = text.sizes.first, text.text.length > 0 else { return nil }
        let lineWidth = text.setter(0).lineWidth
        let wanted = Measure.shortTitleWidth * width
        guard lineWidth > 0, lineWidth < wanted else { return nil }
        let size = min(largest * wanted / lineWidth, Measure.shortTitleLargest * width)
        return size > largest ? size : nil
    }

    /// `value` on the pixel grid; for a line of odd pixels, on a pixel's middle, so it covers
    /// whole pixels.
    static func onGrid(_ value: CGFloat, pixel: CGFloat, line: CGFloat) -> CGFloat {
        let pixels = (line / pixel).rounded()
        let odd = pixels.truncatingRemainder(dividingBy: 2) == 1
        return (value / pixel).rounded() * pixel + (odd ? pixel / 2 : 0)
    }

    static func cgColor(_ color: ReaderColor) -> CGColor {
        CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1)
    }
}

// MARK: - Text

/// One text of a cover (the title or the author) set at one size: its lines, and how far
/// its first line rises above its first baseline and its last falls below its last.
nonisolated struct TextBlock {
    let lines: [(line: CTLine, width: CGFloat, text: String)]
    let size: CGFloat
    let advance: CGFloat
    /// From the first baseline up to the top of the letters: the capitals' height, or for a
    /// Chinese, Japanese or Korean text an ideograph's.
    let top: CGFloat
    /// From the last baseline down to the bottom of the descenders.
    let bottom: CGFloat
    let cutsAWord: Bool
    let isTruncated: Bool

    var height: CGFloat { top + CGFloat(max(lines.count - 1, 0)) * advance + bottom }

    /// The lines centered on `middle`, the first one's letters starting at `top`.
    func placed(top: CGFloat, middle: CGFloat) -> [GeneratedCoverLayout.Line] {
        lines.enumerated().map { index, line in
            GeneratedCoverLayout.Line(
                line: line.line,
                origin: CGPoint(x: middle - line.width / 2, y: top + self.top + CGFloat(index) * advance),
                width: line.width, text: line.text)
        }
    }

    /// `text` at the largest of its sizes (largest first) at which it breaks only between
    /// words and fits `maxHeight` and `maxLines`, in as few lines as fit, made even; at the
    /// smallest size, cut where it fits, when none does. Nil for an empty text.
    ///
    /// A size or two smaller is taken when it saves a line of one short word (an "in" alone
    /// under "Adventures"), or a break inside a Chinese, Japanese or Korean word or after a
    /// hyphen, a dash or a slash, as a typesetter would; such a break is taken only when the
    /// words don't fit whole two sizes down.
    ///
    /// Most titles fit at the largest size, which is tried first. Else the size is found by
    /// halving the list (a text that fits at a size fits at each smaller one), so a long
    /// title is set at a handful of sizes, not at all of them.
    fileprivate static func fit(
        _ text: SizedText, advance: CGFloat, width: CGFloat, maxHeight: CGFloat, maxLines: Int?
    ) -> TextBlock? {
        guard text.text.length > 0, !text.sizes.isEmpty, width > 0 else { return nil }
        let last = text.sizes.count - 1
        var tried: [Int: TextBlock?] = [:]
        // The text at a size, breaking no worse than `quality`, if it fits.
        func block(_ index: Int, breakingUpTo quality: BreakQuality) -> TextBlock? {
            let key = index * 4 + quality.cost
            if let known = tried[key] { return known }
            let setter = text.setter(index)
            let size = text.sizes[index]
            let lineAdvance = size * advance
            let most = min(setter.lines(fitting: maxHeight, advance: lineAdvance), maxLines ?? .max)
            let block = setter.wholeWordLines(width: width, breakingUpTo: quality, maxLines: most).map {
                TextBlock(
                    lines: $0.map(setter.line), size: size, advance: lineAdvance, top: setter.top,
                    bottom: setter.bottom, cutsAWord: false, isTruncated: false)
            }
            tried[key] = block
            return block
        }
        // The first (largest) size in `range` at which it fits, breaking no worse than
        // `quality`.
        func firstFitting(_ quality: BreakQuality, in range: ClosedRange<Int>) -> Int? {
            var fails = range.lowerBound
            guard block(fails, breakingUpTo: quality) == nil else { return fails }
            var fits = range.upperBound
            guard fits > fails, block(fits, breakingUpTo: quality) != nil else { return nil }
            while fits - fails > 1 {
                let middle = (fails + fits) / 2
                if block(middle, breakingUpTo: quality) != nil { fits = middle } else { fails = middle }
            }
            return fits
        }
        let whole = firstFitting(.betweenWords, in: 0...last)
        // Joined, only when the words don't fit whole two sizes further down.
        let joinable: ClosedRange<Int>? =
            switch whole {
            case nil: 0...last
            case let whole? where whole >= 3: 0...(whole - 3)
            default: nil
            }
        if let joinable, let joined = firstFitting(.inAWordsJoint, in: joinable) {
            return block(joined, breakingUpTo: .inAWordsJoint)
        }
        if let whole {
            // A size or two smaller, when that saves a line of one short word.
            for index in whole...min(whole + 2, last) {
                guard let block = block(index, breakingUpTo: .betweenWords) else { break }
                if !Setter.hasShortLine(block) { return block }
            }
            return block(whole, breakingUpTo: .betweenWords)
        }
        // Too long, or a word too wide, even at the smallest size: Core Text's own lines,
        // cut where they stop fitting.
        let setter = text.setter(last)
        let smallest = text.sizes[last]
        let lineAdvance = smallest * advance
        let allowed = max(min(setter.lines(fitting: maxHeight, advance: lineAdvance), maxLines ?? .max), 1)
        var breaks = setter.coreTextLines(width: width, atMost: allowed)
        var lines = breaks.prefix(allowed).map(setter.line)
        let isTruncated = breaks.count > allowed
        if isTruncated {
            breaks = Array(breaks.prefix(allowed))
            lines[allowed - 1] = setter.truncated(from: breaks[allowed - 1].location, width: width)
        }
        return TextBlock(
            lines: lines, size: smallest, advance: lineAdvance, top: setter.top, bottom: setter.bottom,
            cutsAWord: setter.quality(breaks) == .insideAWord, isTruncated: isTruncated)
    }
}

/// Where a text's lines break, from best to worst.
nonisolated enum BreakQuality: Comparable {
    /// Where the system's line breaking allows and, between Chinese, Japanese or Korean
    /// characters, where its word breaking does too: at white space, between Chinese words
    /// (散文 | 两篇), between Thai words.
    case betweenWords
    /// Between two characters of one Chinese, Japanese or Korean word ("散 / 文").
    case insideACJKWord
    /// After a hyphen, a dash or a slash ("Moby- / Dick").
    case inAWordsJoint
    /// Anywhere else: inside a word, or at a name's middle dot.
    case insideAWord

    /// What the break costs lines whose evenness is alike.
    var cost: Int {
        switch self {
        case .betweenWords: 0
        case .insideACJKWord: 1
        case .inAWordsJoint: 2
        case .insideAWord: 3
        }
    }
}

/// A text of a cover as every size sets it: its Unicode scalars and how well a line breaks
/// before each, found once.
nonisolated struct CoverText {
    let string: NSString
    /// Each Unicode scalar's start in UTF-16 units, and the scalar.
    let scalars: [(start: Int, scalar: Unicode.Scalar)]
    /// The index in `scalars` of the scalar that starts at each UTF-16 offset (the text's
    /// end: `scalars.count`); -1 inside a scalar.
    let scalarAt: [Int]
    /// The break before each scalar; before the first, none (`.betweenWords`).
    let breaks: [BreakQuality]
    /// It has a Chinese, Japanese or Korean character: its lines stand as tall as one.
    let isCJK: Bool

    init(_ text: String) {
        let string = text as NSString
        self.string = string
        var scalars: [(start: Int, scalar: Unicode.Scalar)] = []
        var scalarAt = Array(repeating: -1, count: string.length + 1)
        var start = 0
        for scalar in text.unicodeScalars {
            scalarAt[start] = scalars.count
            scalars.append((start, scalar))
            start += scalar.utf16.count
        }
        scalarAt[string.length] = scalars.count
        self.scalars = scalars
        self.scalarAt = scalarAt
        isCJK = scalars.contains { GeneratedCover.isCJK($0.scalar) }
        // Where the system lets a line break (UAX #14 with its dictionaries), and where its
        // words start and end (a dictionary's words in Chinese and Japanese), in UTF-16 offsets.
        let opportunities = Self.tokenStarts(of: string, unit: kCFStringTokenizerUnitLineBreak)
        let words = isCJK ? Self.tokenStarts(of: string, unit: kCFStringTokenizerUnitWordBoundary) : []
        breaks = scalars.indices.map { index in
            guard index > 0 else { return .betweenWords }
            let (offset, after) = scalars[index]
            let before = scalars[index - 1].scalar
            guard opportunities.contains(offset), !Self.dots.contains(before), !Self.dots.contains(after) else {
                return .insideAWord
            }
            if Self.joints.contains(before) { return .inAWordsJoint }
            if GeneratedCover.isCJK(before), GeneratedCover.isCJK(after), !words.contains(offset) {
                return .insideACJKWord
            }
            return .betweenWords
        }
    }

    var length: Int { string.length }

    /// The break at a UTF-16 offset; at the text's ends, none; inside a scalar, the worst.
    func quality(at offset: Int) -> BreakQuality {
        guard offset > 0, offset < length else { return .betweenWords }
        let index = scalarAt[offset]
        return index < 0 ? .insideAWord : breaks[index]
    }

    /// Where the tokens of `unit` start and end. No locale: the system's guess of a short
    /// text's language is often wrong (哈利·波特 as Japanese, whose line breaking keeps
    /// phrases together), and its dictionaries find Chinese and Japanese words without one.
    private static func tokenStarts(of text: NSString, unit: CFOptionFlags) -> Set<Int> {
        let range = CFRange(location: 0, length: text.length)
        let tokenizer = CFStringTokenizerCreate(nil, text as CFString, range, unit, nil)
        var starts: Set<Int> = []
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
            let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            starts.insert(token.location)
            starts.insert(token.location + token.length)
        }
        return starts
    }

    /// A name's middle dot ("哈利·波特"): kept with the names on both sides.
    static let dots = Set("\u{00B7}\u{30FB}\u{2027}".unicodeScalars)
    /// Hyphen, hyphen, en dash, em dash, slash, soft hyphen.
    static let joints = Set("-\u{2010}\u{2013}\u{2014}/\u{00AD}".unicodeScalars)
}

/// A text's sizes (largest first), each set when first asked for and kept: a title is
/// fitted twice when its author is set smaller, at mostly the same sizes.
nonisolated private final class SizedText {
    let text: CoverText
    let sizes: [CGFloat]
    private let font: (CGFloat) -> CTFont
    private var setters: [Int: Setter] = [:]

    init(_ text: CoverText, sizes: [CGFloat], font: @escaping (CGFloat) -> CTFont) {
        self.text = text
        self.sizes = sizes
        self.font = font
    }

    func setter(_ index: Int) -> Setter {
        if let known = setters[index] { return known }
        let setter = Setter(text, font: font(sizes[index]))
        setters[index] = setter
        return setter
    }
}

/// The lines of one text at one size.
nonisolated private struct Setter {
    let text: CoverText
    let attributes: [NSAttributedString.Key: Any]
    let typesetter: CTTypesetter
    let top: CGFloat
    let bottom: CGFloat
    /// Where each scalar starts along the text set on one line, then where it ends; nil for
    /// right-to-left text, which can't be read that way.
    let offsets: [CGFloat]?
    /// The text's width on one line.
    let lineWidth: CGFloat

    init(_ text: CoverText, font: CTFont) {
        self.text = text
        attributes = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                GeneratedCoverLayout.cgColor(GeneratedCover.ink),
        ]
        typesetter = CTTypesetterCreateWithAttributedString(
            NSAttributedString(string: text.string as String, attributes: attributes))
        let size = CTFontGetSize(font)
        // An ideograph stands about 0.88 of the size above its baseline; capitals their
        // height.
        top = text.isCJK ? max(size * 0.88, CTFontGetCapHeight(font)) : CTFontGetCapHeight(font)
        bottom = CTFontGetDescent(font)
        let whole = CTTypesetterCreateLine(typesetter, CFRange(location: 0, length: 0))
        offsets = Self.offsets(of: text, along: whole)
        lineWidth = Self.width(of: whole)
    }

    var length: Int { text.length }

    /// Each scalar's leading edge along `line`, then the text's end, read in one pass; nil
    /// when they don't run left to right.
    private static func offsets(of text: CoverText, along line: CTLine) -> [CGFloat]? {
        var leading = [CGFloat](repeating: .nan, count: text.length + 1)
        CTLineEnumerateCaretOffsets(line) { offset, index, isLeading, _ in
            if isLeading, index >= 0, index < leading.count, leading[index].isNaN { leading[index] = CGFloat(offset) }
        }
        // A scalar with no edge of its own (inside a cluster): asked for alone.
        var offsets = text.scalars.map { scalar in
            leading[scalar.start].isNaN ? CGFloat(CTLineGetOffsetForStringIndex(line, scalar.start, nil)) : leading[scalar.start]
        }
        offsets.append(CGFloat(CTLineGetOffsetForStringIndex(line, text.length, nil)))
        guard zip(offsets, offsets.dropFirst()).allSatisfy({ $0 <= $1 + 0.01 }) else { return nil }
        return offsets
    }

    /// How many lines fit `height`, `advance` apart (none when not one does).
    func lines(fitting height: CGFloat, advance: CGFloat) -> Int {
        let room = ((height - top - bottom) / advance).rounded(.down) + 1
        return room.isFinite ? Int(min(max(room, 0), CGFloat(Int32.max))) : .max
    }

    // MARK: Lines

    /// The fewest lines no wider than `width` that break no worse than `quality`, made as
    /// even as can be: the breaks with the least sum of the lines' squared widths. Nil when a
    /// word is wider than `width`, or they are more than `maxLines`. The widths are read off
    /// the text set on one line; for right-to-left text, which can't be, Core Text's own
    /// lines at the narrowest width that keeps their number.
    func wholeWordLines(width: CGFloat, breakingUpTo quality: BreakQuality, maxLines: Int) -> [CFRange]? {
        guard let offsets else { return narrowestCoreTextLines(width: width, breakingUpTo: quality, maxLines: maxLines) }
        return evenLines(width: width, quality: quality, offsets: offsets, maxLines: maxLines)
    }

    /// `wholeWordLines` read off `offsets`.
    private func evenLines(width: CGFloat, quality: BreakQuality, offsets: [CGFloat], maxLines: Int) -> [CFRange]? {
        let scalars = text.scalars
        // The scalars a line may start at (white space stays at the end of the line before),
        // and the text's end.
        var bounds = [0]
        for index in scalars.indices.dropFirst()
        where !scalars[index].scalar.properties.isWhitespace && text.breaks[index] <= quality {
            bounds.append(index)
        }
        bounds.append(scalars.count)
        let starts = bounds.map { offsets[$0] }
        // A line ending at a bound shows up to its last scalar that is not white space.
        let ends = bounds.map { bound in
            var end = bound
            while end > 0, scalars[end - 1].scalar.properties.isWhitespace { end -= 1 }
            return offsets[end]
        }
        let count = bounds.count
        func lineWidth(_ p: Int, _ q: Int) -> CGFloat { ends[q] - starts[p] }
        // The fewest lines: each as long as fits. Given up once a word doesn't fit or they
        // are too many, so a long text costs no more than the lines that fit.
        var lines = 0
        var p = 0
        while p < count - 1 {
            var q = p + 1
            guard lineWidth(p, q) <= width, lines < maxLines else { return nil }
            while q + 1 < count, lineWidth(p, q + 1) <= width { q += 1 }
            p = q
            lines += 1
        }
        guard lines > 0 else { return nil }
        // The most even breaks into that many: cost[l][q] is the least sum of squares that
        // sets the text up to bounds[q] in l lines. Sums alike (within a hair: a Chinese
        // title's lines of whole characters often are) go to the fewer worse breaks, then
        // to the longer lines first, so a title breaks alike in every box.
        let alike = width * width * 1e-4
        var cost = Array(repeating: Array(repeating: CGFloat.infinity, count: count), count: lines + 1)
        var worse = Array(repeating: Array(repeating: 0, count: count), count: lines + 1)
        var from = Array(repeating: Array(repeating: -1, count: count), count: lines + 1)
        cost[0][0] = 0
        for line in 1...lines {
            for q in 1..<count {
                // From the shortest last line to the longest: a later one replaces it only
                // when it is clearly more even, or as even with fewer worse breaks.
                var p = q - 1
                while p >= 0, lineWidth(p, q) <= width {
                    if cost[line - 1][p] < .infinity {
                        let total = cost[line - 1][p] + lineWidth(p, q) * lineWidth(p, q)
                        let breaks = worse[line - 1][p] + (p > 0 ? text.breaks[bounds[p]].cost : 0)
                        let best = cost[line][q]
                        if total < best - alike || (total <= best + alike && breaks < worse[line][q]) {
                            cost[line][q] = total
                            worse[line][q] = breaks
                            from[line][q] = p
                        }
                    }
                    p -= 1
                }
            }
        }
        guard cost[lines][count - 1] < .infinity else { return nil }
        var ranges: [CFRange] = []
        var q = count - 1
        for line in stride(from: lines, to: 0, by: -1) {
            let p = from[line][q]
            let start = scalars[bounds[p]].start
            let end = bounds[q] == scalars.count ? length : scalars[bounds[q]].start
            ranges.insert(CFRange(location: start, length: end - start), at: 0)
            q = p
        }
        // Set alone, a line can come out a little wider than its part of the whole (kerning,
        // shaping at its ends): then Core Text's own lines.
        guard ranges.allSatisfy({ self.line($0).width <= width + 0.5 }) else {
            return narrowestCoreTextLines(width: width, breakingUpTo: quality, maxLines: maxLines)
        }
        return ranges
    }

    /// Core Text's lines at `width`, as ranges of the text; past `limit`, one more and no
    /// further (that there are more is all a caller needs, and a long text costs no more).
    func coreTextLines(width: CGFloat, atMost limit: Int = .max) -> [CFRange] {
        var ranges: [CFRange] = []
        var start = 0
        while start < length, ranges.count <= limit {
            let count = max(CTTypesetterSuggestLineBreak(typesetter, start, Double(width)), 1)
            ranges.append(CFRange(location: start, length: count))
            start += count
        }
        return ranges
    }

    /// Core Text's lines at the narrowest width that keeps their number and breaks no worse:
    /// lines of about one length. Nil when they break worse than `ceiling` or are more than
    /// `maxLines`.
    func narrowestCoreTextLines(width: CGFloat, breakingUpTo ceiling: BreakQuality, maxLines: Int) -> [CFRange]? {
        let lines = coreTextLines(width: width, atMost: maxLines)
        let quality = quality(lines)
        guard quality <= ceiling, quality < .insideAWord, lines.count <= maxLines else { return nil }
        var wide = width
        var narrow: CGFloat = 0
        for _ in 0..<12 {
            let middle = (wide + narrow) / 2
            let breaks = coreTextLines(width: middle, atMost: lines.count)
            if breaks.count <= lines.count, self.quality(breaks) <= quality {
                wide = middle
            } else {
                narrow = middle
            }
        }
        return coreTextLines(width: wide)
    }

    // MARK: Breaks

    /// The worst break among the lines' ends (the text's own end is none).
    func quality(_ ranges: [CFRange]) -> BreakQuality {
        ranges.dropLast().map { text.quality(at: $0.location + $0.length) }.max() ?? .betweenWords
    }

    /// Some line, of several, is one short word: under 40% of the widest line, with no
    /// break inside it (Chinese and Japanese lines, which are made even, never count).
    static func hasShortLine(_ block: TextBlock) -> Bool {
        guard block.lines.count > 1, let widest = block.lines.map(\.width).max() else { return false }
        return block.lines.contains { line in
            line.width < widest * 0.4
                && !line.text.unicodeScalars.contains { $0.properties.isWhitespace || GeneratedCover.isCJK($0) }
        }
    }

    // MARK: Drawing

    /// One line, without the white space at its end.
    func line(_ range: CFRange) -> (line: CTLine, width: CGFloat, text: String) {
        let line = CTTypesetterCreateLine(typesetter, range)
        let text = text.string.substring(with: NSRange(location: range.location, length: range.length))
        return (line, Self.width(of: line), text.trimmingCharacters(in: .whitespaces))
    }

    /// The text from `start` to its end on one line of `width`: cut after the last word that
    /// fits with an ellipsis; inside a word only when the first one is too wide.
    func truncated(from start: Int, width: CGFloat) -> (line: CTLine, width: CGFloat, text: String) {
        let ellipsis = "\u{2026}"
        var best: (line: CTLine, text: String)?
        for scalar in text.scalars where scalar.start > start {
            guard text.quality(at: scalar.start) == .betweenWords else { continue }
            let piece = text.string.substring(with: NSRange(location: start, length: scalar.start - start))
                .trimmingCharacters(in: .whitespaces)
            guard !piece.isEmpty else { continue }
            let candidate = makeLine(piece + ellipsis)
            if Self.width(of: candidate) > width { break }
            best = (candidate, piece + ellipsis)
        }
        if let best { return (best.line, Self.width(of: best.line), best.text) }
        // The first word alone is too wide: cut inside it.
        let rest = makeLine(text.string.substring(from: start))
        let cut = CTLineCreateTruncatedLine(rest, Double(width), .end, makeLine(ellipsis)) ?? rest
        let kept = min(CTLineGetStringRange(cut).length, length - start)
        return (
            cut, Self.width(of: cut), text.string.substring(with: NSRange(location: start, length: kept)) + ellipsis
        )
    }

    private func makeLine(_ string: String) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    }

    static func width(of line: CTLine) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
    }
}
