import EPUBImport
import Foundation

/// Run properties (`w:rPr`) as one level of the style hierarchy states them: nil is "not
/// said here". Levels are layered with `merged(over:)`: document defaults, the paragraph
/// style's chain, then the run's own; the character style's chain goes between the last
/// two with `toggled(over:)`.
///
/// Bold, italic and strikethrough are toggle properties (ECMA-376 17.7.3): a character
/// style that sets one turns over what the paragraph style made of it, so emphasis inside
/// a quotation (Word's Quote and Emphasis styles are both italic) is upright, as Word draws
/// it. A style chain itself layers by override, and the run's own formatting sets the value
/// outright.
struct RunProperties: Sendable, Equatable {
    var bold: Bool?
    var italic: Bool?
    var underline: Bool?
    var strike: Bool?
    /// Nil: not said; `.some(nil)`: automatic.
    var color: UInt32??
    /// Half-points.
    var size: Int?
    var vertical: RunStyle.Vertical?
    var hidden: Bool?

    init() {}

    init(_ element: LXNode?) {
        guard let element else { return }
        // Complex-script bold and italic count when the plain property is not given.
        bold = DOCXMarkup.toggle(element.child(named: "b")) ?? DOCXMarkup.toggle(element.child(named: "bcs"))
        italic = DOCXMarkup.toggle(element.child(named: "i")) ?? DOCXMarkup.toggle(element.child(named: "ics"))
        if let underline = element.child(named: "u") {
            let value = underline.wordAttribute("val")?.lowercased()
            self.underline = value != "none" && value != "0" && value != "false"
        }
        let strike = DOCXMarkup.toggle(element.child(named: "strike"))
        let doubleStrike = DOCXMarkup.toggle(element.child(named: "dstrike"))
        if strike != nil || doubleStrike != nil { self.strike = (strike ?? false) || (doubleStrike ?? false) }
        if let color = element.child(named: "color") {
            let value = color.wordAttribute("val")
            // Black is the automatic color as far as the reader is concerned.
            let parsed = DOCXMarkup.color(value)
            self.color = .some(parsed == 0 ? nil : parsed)
        }
        if let size = DOCXMarkup.integer(element.childValue("sz")), (2...3276).contains(size) { self.size = size }
        switch element.childValue("vertalign")?.lowercased() {
        case "superscript": vertical = .superscript
        case "subscript": vertical = .subscript
        case "baseline": vertical = .baseline
        default: break
        }
        hidden = DOCXMarkup.toggle(element.child(named: "vanish"))
    }

    /// `self` stated over `base`: what `self` says wins.
    func merged(over base: RunProperties) -> RunProperties {
        var result = base
        if let bold { result.bold = bold }
        if let italic { result.italic = italic }
        if let underline { result.underline = underline }
        if let strike { result.strike = strike }
        if let color { result.color = .some(color) }
        if let size { result.size = size }
        if let vertical { result.vertical = vertical }
        if let hidden { result.hidden = hidden }
        return result
    }

    /// A character style's chain (`self`) over its paragraph's run properties: the toggle
    /// properties it sets on turn over the paragraph's value, one it sets off leaves it as
    /// it is (ECMA-376 17.7.3); everything else is `merged(over:)`.
    func toggled(over base: RunProperties) -> RunProperties {
        var result = merged(over: base)
        result.bold = Self.toggle(bold, over: base.bold)
        result.italic = Self.toggle(italic, over: base.italic)
        result.strike = Self.toggle(strike, over: base.strike)
        return result
    }

    private static func toggle(_ value: Bool?, over base: Bool?) -> Bool? {
        value == true ? !(base ?? false) : base
    }

    /// The size of text no level sizes: Word's 10 points, in half-points.
    static let defaultSize = 20

    /// What the run looks like once every level is applied.
    var resolved: RunStyle {
        RunStyle(
            bold: bold ?? false, italic: italic ?? false, underline: underline ?? false, strike: strike ?? false,
            color: color ?? nil, size: size ?? Self.defaultSize, vertical: vertical ?? .baseline, hidden: hidden ?? false)
    }
}

/// A run's resolved look: what the reader's style runs are worked out from.
struct RunStyle: Sendable, Hashable {
    enum Vertical: Sendable, Hashable { case baseline, superscript, `subscript` }

    var bold = false
    var italic = false
    var underline = false
    var strike = false
    /// Nil: automatic (the body's color).
    var color: UInt32?
    /// Half-points; resolved runs always have one (`RunProperties.defaultSize` when no
    /// level says).
    var size: Int?
    var vertical = Vertical.baseline
    var hidden = false
}

/// A paragraph border side (`w:pBdr/w:left` ...).
struct BorderSide: Sendable, Equatable {
    var isVisible: Bool
    var color: UInt32?

    init(_ element: LXNode) {
        let value = element.wordAttribute("val")?.lowercased() ?? "none"
        isVisible = value != "none" && value != "nil"
        color = DOCXMarkup.color(element.wordAttribute("color"))
    }
}

/// Paragraph properties (`w:pPr`) as one level states them; layered like `RunProperties`.
struct ParagraphProperties: Sendable, Equatable {
    var styleID: String?
    var justification: String?
    var leftIndent: Int?
    var firstLine: Int?
    var hanging: Int?
    var firstLineChars: Int?
    var hangingChars: Int?
    var leftBorder: BorderSide?
    var topBorder: BorderSide?
    var rightBorder: BorderSide?
    var bottomBorder: BorderSide?
    /// The paragraph is shaded (a fill other than white or automatic).
    var shaded: Bool?
    /// 0...8; 9 (body text) is kept as said, to override a heading style.
    var outlineLevel: Int?
    var numberingID: String?
    var numberingLevel: Int?

    init() {}

    init(_ element: LXNode?) {
        guard let element else { return }
        styleID = element.childValue("pstyle")
        justification = element.childValue("jc")?.lowercased()
        if let indent = element.child(named: "ind") { readIndentation(indent) }
        if let borders = element.child(named: "pbdr") {
            leftBorder = (borders.child(named: "left") ?? borders.child(named: "start")).map(BorderSide.init)
            rightBorder = (borders.child(named: "right") ?? borders.child(named: "end")).map(BorderSide.init)
            topBorder = borders.child(named: "top").map(BorderSide.init)
            bottomBorder = borders.child(named: "bottom").map(BorderSide.init)
        }
        if let shading = element.child(named: "shd") {
            let fill = DOCXMarkup.color(shading.wordAttribute("fill"))
            let pattern = shading.wordAttribute("val")?.lowercased() ?? "clear"
            let patternColor = DOCXMarkup.color(shading.wordAttribute("color"))
            shaded = (fill != nil && fill != 0xFFFFFF)
                || (pattern == "solid" && patternColor != nil && patternColor != 0xFFFFFF)
        }
        if let level = DOCXMarkup.integer(element.childValue("outlinelvl")), (0...9).contains(level) {
            outlineLevel = level
        }
        if let numbering = element.child(named: "numpr") {
            numberingID = numbering.childValue("numid")
            numberingLevel = DOCXMarkup.integer(numbering.childValue("ilvl"))
        }
    }

    /// Only the indentation an `ind` element states.
    init(indentation indent: LXNode) {
        readIndentation(indent)
    }

    private mutating func readIndentation(_ indent: LXNode) {
        leftIndent = DOCXMarkup.integer(indent.wordAttribute("left") ?? indent.wordAttribute("start"))
        firstLine = DOCXMarkup.integer(indent.wordAttribute("firstLine"))
        hanging = DOCXMarkup.integer(indent.wordAttribute("hanging"))
        firstLineChars = DOCXMarkup.integer(indent.wordAttribute("firstLineChars"))
        hangingChars = DOCXMarkup.integer(indent.wordAttribute("hangingChars"))
    }

    func merged(over base: ParagraphProperties) -> ParagraphProperties {
        var result = base
        if let styleID { result.styleID = styleID }
        if let justification { result.justification = justification }
        if let leftIndent { result.leftIndent = leftIndent }
        if let firstLine { result.firstLine = firstLine }
        if let hanging { result.hanging = hanging }
        if let firstLineChars { result.firstLineChars = firstLineChars }
        if let hangingChars { result.hangingChars = hangingChars }
        if let leftBorder { result.leftBorder = leftBorder }
        if let topBorder { result.topBorder = topBorder }
        if let rightBorder { result.rightBorder = rightBorder }
        if let bottomBorder { result.bottomBorder = bottomBorder }
        if let shaded { result.shaded = shaded }
        if let outlineLevel { result.outlineLevel = outlineLevel }
        if let numberingID { result.numberingID = numberingID }
        if let numberingLevel { result.numberingLevel = numberingLevel }
        return result
    }

    /// The first line starts further in than the rest.
    var isIndented: Bool {
        if (hangingChars ?? 0) > 0 || (hanging ?? 0) > 0 { return false }
        if let firstLineChars, firstLineChars != 0 { return firstLineChars > 0 }
        return (firstLine ?? 0) > 0
    }
}
