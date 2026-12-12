import Foundation
import CoreModel

/// The look of a stretch of text, and of the paragraph it is in: what the style runs are
/// made from (decision 70). Its weight and slant make the book's own bold and italic, never
/// strong and emphasis, which come from the elements (`ContentConverter`).
struct TextStyle: Hashable {
    var color: CSSColor
    var fontSize: Double
    /// 1...1000; 400 is normal.
    var fontWeight: Int
    var italic: Bool
    /// Inside a `<strong>` or `<b>`, whose strong run already sets the text bold.
    var inStrong: Bool
    /// Inside an `<em>` or `<i>`, whose emphasis run already slants the text.
    var inEmphasis: Bool
    var underline: Bool
    var lineThrough: Bool
    /// .superscript, .subscript or .baseline.
    var position: CSSKeyword
    var inHeading: Bool
    /// The innermost block's alignment (.left, .right, .center, .justify, .start or .end).
    var alignment: CSSKeyword
    /// The innermost block's first line is indented.
    var indented: Bool
    /// The innermost block's own left margin and padding, px.
    var inset: Double
}

/// A block the source sets off from the body: a quotation or verse (`quote`), or a framed or
/// tinted note (`box`).
struct BlockDecoration {
    var rawRange: Range<Int>
    var kind: ChapterContent.StyleRun.BlockKind
    var accent: CSSColor?
    /// Set off only by its left margin and padding: it must have more of them than the
    /// document's own paragraphs (decided once those are known).
    var byInset: Bool
    var inset: Double
    var fontSize: Double
    /// `<blockquote>`: a quotation by its markup, whatever else the document looks like.
    var isQuotation: Bool
}

/// Follows the cascade through one document as the converter walks it: the computed style
/// of every open element, and which stretches of the raw text have which `TextStyle`.
struct BookStyleTracker {
    /// How the converter treats an element. `emphasis` and `strong` are inline elements the
    /// converter marks with runs of their own.
    enum Role {
        case block, heading, inline, emphasis, strong, other

        var isInline: Bool {
            switch self {
            case .inline, .emphasis, .strong: true
            case .block, .heading, .other: false
            }
        }
    }

    private let cascade: CSSCascade

    private struct Frame {
        let style: CSSComputedStyle
        /// Equal for elements whose ancestors and own attributes are alike, which therefore
        /// match the same rules, and so do their children.
        let context: Int
        let textStyle: Int
        let paragraph: Paragraph
        let headingDepth: Int
        /// In a strong or emphasis element, at any depth.
        let inStrong: Bool
        let inEmphasis: Bool
        let decoration: PendingDecoration?
        /// The last child without attributes and its style, for the next such child.
        var lastPlainChild: (name: String, role: Role, entry: Shared)?
    }

    private struct Paragraph: Hashable {
        var alignment: CSSKeyword
        var indented: Bool
        var inset: Double
    }

    private struct PendingDecoration {
        var start: Int
        var kind: ChapterContent.StyleRun.BlockKind
        var accent: CSSColor?
        var byInset: Bool
        var isQuotation: Bool
    }

    /// Elements in the same context with the same name and the attributes that styles look at
    /// get the same style: most elements are computed once per document.
    private struct ShareKey: Hashable {
        /// The parent's context.
        var parent: Int
        var name: String
        var role: Role
        var id: String?
        var classes: String?
        var style: String?
        var hints: String?
        var attributes: [String] = []
        var first = false
        var last = false
    }

    private struct Shared {
        let context: Int
        let style: CSSComputedStyle
        let textStyle: Int
        let paragraph: Paragraph
        let decoration: PendingDecoration?
    }

    private var path: [CSSElement] = []
    private var frames: [Frame] = []
    private var nextContext = 1
    private var rootFontSize = CSSCascade.mediumFontSize
    private var shared: [ShareKey: Shared] = [:]
    private var inlineStyles: [String: [CSSDeclaration]] = [:]
    private var scratch: [Int] = []
    private var matchBudget = CSSCascade.matchBudget

    private(set) var textStyles: [TextStyle] = []
    private var textStyleIndex: [TextStyle: Int] = [:]
    /// Where each style starts in the raw text, in order; each lasts until the next.
    /// `afterSpace`: the raw text before it ends in a space or a break (or there is none), so
    /// a space that collapses with the segment's own belongs to what comes before.
    private(set) var segments: [(start: Int, style: Int, afterSpace: Bool)] = []
    private(set) var decorations: [BlockDecoration] = []
    /// `<body>`'s style: the reference when the document has no body text.
    private(set) var bodyStyle: CSSComputedStyle?
    /// The page's color: the body's or the root's background, else white.
    private(set) var pageColor = CSSColor.white

    /// Longest `style` attribute read.
    static let maxInlineStyleLength = 16 * 1024

    init(cascade: CSSCascade) {
        self.cascade = cascade
        let base = CSSComputedStyle()
        let paragraph = Paragraph(alignment: base.textAlign, indented: false, inset: 0)
        let style = TextStyle(
            color: base.color, fontSize: base.fontSize, fontWeight: base.fontWeight, italic: base.italic,
            inStrong: false, inEmphasis: false, underline: false, lineThrough: false, position: .baseline,
            inHeading: false, alignment: paragraph.alignment, indented: false, inset: 0)
        textStyles = [style]
        textStyleIndex = [style: 0]
        segments = [(0, 0, true)]
        frames = [Frame(
            style: base, context: 0, textStyle: 0, paragraph: paragraph, headingDepth: 0, inStrong: false,
            inEmphasis: false, decoration: nil)]
    }

    private var current: Frame { frames[frames.count - 1] }

    /// Some selector match was cut off: the elements after it were styled without the sheets.
    var spentMatchBudget: Bool { matchBudget <= 0 }

    // MARK: Walk

    /// An element opens at raw offset `offset`; `afterSpace` when the raw text so far ends in
    /// a space or a break.
    mutating func enter(
        _ node: LXNode, name: String, role: Role, at offset: Int, afterSpace: Bool = true, isFirstChild: Bool = true,
        isLastChild: Bool = true
    ) {
        let parent = current
        let hasAttributes = node.hasAttributes
        var element = CSSElement(name: name, id: nil, classes: [])
        element.isRoot = path.isEmpty && name == "html"
        element.isFirstChild = isFirstChild
        element.isLastChild = isLastChild

        var key = ShareKey(parent: parent.context, name: name, role: role)
        if cascade.usesChildPositions {
            key.first = isFirstChild
            key.last = isLastChild
        }
        if hasAttributes {
            let id = node.attribute("id")
            let classes = node.attribute("class")
            element.id = id
            if let classes {
                let names = classes.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\u{0C}" })
                element.classes = Array(names.prefix(CSSElement.maxClasses))
                key.classes = classes
            }
            // An id is left out of the key unless a rule names it: books give many paragraphs
            // one, and elements alike must share their style however many there are. (An
            // attribute selector sees it among the attributes, which are in the key.)
            if let id, cascade.referencedIDs.contains(id) { key.id = id }
            key.style = node.attribute("style")
            switch name {
            case "font": key.hints = [node.attribute("color"), node.attribute("size")].map { $0 ?? "\u{0}" }.joined(separator: "\u{1}")
            case "a", "area", "link":
                element.isLink = node.attribute("href") != nil
                key.hints = element.isLink ? "link" : nil
            default: key.hints = node.attribute("align")
            }
            if cascade.usesAttributes {
                // A value too long to compare cheaply is only there for `[name]`, as a long
                // `style` attribute is not read.
                element.attributes = node.attributeList.prefix(CSSElement.maxAttributes).map { attribute in
                    (name: attribute.name.lowercased(),
                     value: attribute.value.utf8.count <= CSSElement.maxAttributeValueLength ? attribute.value : nil)
                }
                key.attributes = element.attributes.flatMap { [$0.name, $0.value ?? "\u{0}"] }
            }
        }
        path.append(element)

        // Runs of bare siblings (`<p>` after `<p>`) skip even the lookup.
        let isPlain = !hasAttributes && !cascade.usesChildPositions
        let entry: Shared
        if isPlain, let previous = parent.lastPlainChild, previous.name == name, previous.role == role {
            entry = previous.entry
        } else if let cached = shared[key] {
            entry = cached
        } else {
            entry = compute(node, element: element, name: name, role: role, parent: parent, styleAttribute: key.style)
            if shared.count < 4096 { shared[key] = entry }
        }
        if isPlain { frames[frames.count - 1].lastPlainChild = (name, role, entry) }
        if element.isRoot || name == "html" { rootFontSize = entry.style.fontSize }
        if name == "body" || name == "html" { notePage(entry.style, isBody: name == "body") }

        var decoration = entry.decoration
        decoration?.start = offset
        frames.append(Frame(
            style: entry.style, context: entry.context, textStyle: entry.textStyle, paragraph: entry.paragraph,
            headingDepth: parent.headingDepth + (role == .heading ? 1 : 0), inStrong: parent.inStrong || role == .strong,
            inEmphasis: parent.inEmphasis || role == .emphasis, decoration: decoration))
        setTextStyle(entry.textStyle, at: offset, afterSpace: afterSpace)
    }

    /// The element opened last closes at raw offset `offset`.
    mutating func exit(at offset: Int, afterSpace: Bool = true) {
        guard frames.count > 1 else { return }
        let frame = frames.removeLast()
        path.removeLast()
        if let pending = frame.decoration, pending.start < offset {
            decorations.append(BlockDecoration(
                rawRange: pending.start..<offset, kind: pending.kind, accent: pending.accent, byInset: pending.byInset,
                inset: frame.style.inset, fontSize: frame.style.fontSize, isQuotation: pending.isQuotation))
        }
        setTextStyle(current.textStyle, at: offset, afterSpace: afterSpace)
    }

    private mutating func setTextStyle(_ style: Int, at offset: Int, afterSpace: Bool) {
        guard let last = segments.last, last.style != style else { return }
        if last.start >= offset {
            segments.removeLast()
            if let previous = segments.last, previous.style == style { return }
        }
        segments.append((offset, style, afterSpace))
    }

    private mutating func notePage(_ style: CSSComputedStyle, isBody: Bool) {
        if isBody { bodyStyle = style }
        if !style.background.isTransparent {
            pageColor = style.background.composited(over: isBody ? pageColor : .white)
        }
    }

    // MARK: Computing

    private mutating func compute(
        _ node: LXNode, element: CSSElement, name: String, role: Role, parent: Frame, styleAttribute: String?
    ) -> Shared {
        let isBlock = role == .block || role == .heading
        let matches = cascade.matches(path, scratch: &scratch, budget: &matchBudget)
        var inline: [CSSDeclaration] = []
        if let styleAttribute, styleAttribute.utf8.count <= Self.maxInlineStyleLength {
            if let cached = inlineStyles[styleAttribute] {
                inline = cached
            } else {
                inline = CSSDeclarationParser.parse(styleAttribute)
                if inlineStyles.count < 1024 { inlineStyles[styleAttribute] = inline }
            }
        }
        let hints = node.hasAttributes ? HTMLPresentation.hints(name) { node.attribute($0) } : []
        let style = CSSCascade.compute(
            parent: parent.style, rootFontSize: rootFontSize, isBlock: isBlock,
            userAgent: HTMLPresentation.userAgentDefaults(name), hints: hints, matches: matches, inline: inline)

        let paragraph = isBlock
            ? Paragraph(alignment: style.textAlign, indented: style.textIndent > 0, inset: (style.inset * 100).rounded() / 100)
            : parent.paragraph
        let inHeading = parent.headingDepth > 0 || role == .heading
        // As `inHeading`, these follow from the parent's context and the role, which are in
        // the share key: elements sharing a style share them.
        let textStyle = TextStyle(
            color: style.color.composited(over: .white), fontSize: style.fontSize, fontWeight: style.fontWeight,
            italic: style.italic, inStrong: parent.inStrong || role == .strong,
            inEmphasis: parent.inEmphasis || role == .emphasis, underline: style.underline,
            lineThrough: style.lineThrough, position: style.position, inHeading: inHeading,
            alignment: paragraph.alignment, indented: paragraph.indented, inset: paragraph.inset)
        let index: Int
        if let known = textStyleIndex[textStyle] {
            index = known
        } else {
            index = textStyles.count
            textStyles.append(textStyle)
            textStyleIndex[textStyle] = index
        }

        var decoration: PendingDecoration?
        let setsOff = role == .block || (role.isInline && style.display == .block)
        if setsOff, !inHeading, style.display != .none, !Self.neverSetOff.contains(name) {
            decoration = Self.decoration(of: style, name: name, page: pageColor)
        }
        nextContext += 1
        return Shared(context: nextContext, style: style, textStyle: index, paragraph: paragraph, decoration: decoration)
    }

    /// The root, the body and the inside of tables are never set off: a frame around every
    /// cell is a grid, not a note.
    private static let neverSetOff: Set<String> = [
        "html", "body", "td", "th", "tr", "thead", "tbody", "tfoot", "caption", "li", "dt", "dd", "hr", "figcaption",
    ]

    /// Lists, tables, figures and preformatted text are indented for their own sake (a book's
    /// sheet often gives lists back their indent): a margin alone does not make them a
    /// quotation. A frame, a rule or a tint still sets them off.
    private static let indentedForThemselves: Set<String> = [
        "ul", "ol", "dl", "menu", "dir", "pre", "figure", "table",
    ]

    /// How a block is set off, if it is: a frame on every side or a tint makes a box; a rule
    /// on the leading side, `<blockquote>` or a wide left margin makes a quotation.
    private static func decoration(of style: CSSComputedStyle, name: String, page: CSSColor) -> PendingDecoration? {
        let borders = style.borders
        if let left = borders.left, borders.top != nil, borders.right != nil, borders.bottom != nil {
            return PendingDecoration(
                start: 0, kind: .box, accent: left.composited(over: page), byInset: false, isQuotation: false)
        }
        if let rule = borders.left {
            return PendingDecoration(
                start: 0, kind: .quote, accent: rule.composited(over: page), byInset: false, isQuotation: false)
        }
        if !style.background.isTransparent, !style.background.composited(over: page).isClose(to: page, tolerance: 2) {
            return PendingDecoration(start: 0, kind: .box, accent: nil, byInset: false, isQuotation: false)
        }
        if name == "blockquote" {
            return PendingDecoration(start: 0, kind: .quote, accent: nil, byInset: false, isQuotation: true)
        }
        if style.inset >= 1.5 * style.fontSize, !indentedForThemselves.contains(name) {
            return PendingDecoration(start: 0, kind: .quote, accent: nil, byInset: true, isQuotation: false)
        }
        return nil
    }

    // MARK: Runs

    /// The style runs of the normalized text, against the document's dominant body style,
    /// with the converter's heading, emphasis and strong runs (`structure`) among them.
    func runs(
        in normalized: NormalizedText, rawLength: Int, structure: [ChapterContent.StyleRun]
    ) -> [ChapterContent.StyleRun] {
        BookStyleRuns(
            textStyles: textStyles, segments: segments, decorations: decorations, rawLength: rawLength,
            bodyStyle: bodyStyle.map { style in
                TextStyle(
                    color: style.color.composited(over: .white), fontSize: style.fontSize, fontWeight: style.fontWeight,
                    italic: style.italic, inStrong: false, inEmphasis: false, underline: false, lineThrough: false,
                    position: .baseline, inHeading: false, alignment: style.textAlign, indented: style.textIndent > 0,
                    inset: 0)
            }
        ).runs(in: normalized, structure: structure)
    }
}
