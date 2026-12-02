import Foundation

/// The properties the book's formatting is taken from (decision 70). Everything else a style
/// sheet sets (font families, line height, background images, shadows, widths, positions
/// other than inline text moved up or down) is not kept: the reader's own appearance decides
/// those. Weights and slants make the book's own bold and italic, never emphasis or strong,
/// which come from the elements.
enum CSSProperty: Int, CaseIterable, Sendable {
    case color, fontSize, fontWeight, fontStyle, textAlign, textIndent
    case textDecorationLine, verticalAlign
    case marginLeft, paddingLeft
    case borderTopWidth, borderRightWidth, borderBottomWidth, borderLeftWidth
    case borderTopStyle, borderRightStyle, borderBottomStyle, borderLeftStyle
    case borderTopColor, borderRightColor, borderBottomColor, borderLeftColor
    case backgroundColor, display
    case position, top, bottom

    /// Inherited properties take the parent's value when nothing sets them.
    var isInherited: Bool {
        switch self {
        case .color, .fontSize, .fontWeight, .fontStyle, .textAlign, .textIndent: true
        default: false
        }
    }

    static let borderWidths: [CSSProperty] = [.borderTopWidth, .borderRightWidth, .borderBottomWidth, .borderLeftWidth]
    static let borderStyles: [CSSProperty] = [.borderTopStyle, .borderRightStyle, .borderBottomStyle, .borderLeftStyle]
    static let borderColors: [CSSProperty] = [.borderTopColor, .borderRightColor, .borderBottomColor, .borderLeftColor]
}

enum CSSLengthUnit: Sendable, Hashable {
    /// Absolute units are converted to px when parsed.
    case px, em, rem, ex, ch, percent
}

struct CSSLength: Sendable, Hashable {
    var value: Double
    var unit: CSSLengthUnit

    static let zero = CSSLength(value: 0, unit: .px)
}

enum CSSKeyword: Sendable, Hashable {
    /// `font-style: normal`.
    case normal
    /// `font-weight: bolder` and `lighter`, relative to the parent's weight.
    case bolder, lighter
    /// `font-style: italic`, and `oblique` at any angle but 0.
    case italic
    case superscript, `subscript`, baseline
    case left, right, center, justify, start, end
    case none, visible
    case block, inline
    /// `position: relative`; every other position is `.none` (not moved where it stands).
    case relative
    /// `top: auto`, `bottom: auto`.
    case auto
}

/// A declared value, checked against the property's grammar when the sheet is parsed.
enum CSSValue: Sendable, Hashable {
    case inherit, initial, unset
    case color(CSSColor)
    case currentColor
    case length(CSSLength)
    /// A font weight, 1...1000 (`normal` is 400, `bold` 700).
    case weight(Int)
    case keyword(CSSKeyword)
    case decorationLines(underline: Bool, lineThrough: Bool)
}

struct CSSDeclaration: Sendable, Hashable {
    var property: CSSProperty
    var value: CSSValue
    var important: Bool
}

/// Parses declaration blocks (`color: red; margin: 0 2em`) into the longhands the cascade
/// uses. A declaration that does not fit its property's grammar is dropped, as CSS drops it,
/// so an earlier valid one stays in force.
enum CSSDeclarationParser {
    /// Most declarations one block yields; real blocks have a few dozen.
    static let maxDeclarationsPerBlock = 1024

    static func parse(_ text: String) -> [CSSDeclaration] {
        parseBlock(CSSTokenizer.tokenize(text)[...])
    }

    /// The contents of a `{}` block (or a `style` attribute).
    static func parseBlock(_ tokens: ArraySlice<CSSToken>) -> [CSSDeclaration] {
        var declarations: [CSSDeclaration] = []
        var start = tokens.startIndex
        var index = tokens.startIndex
        var nesting = 0
        while index <= tokens.endIndex {
            let atEnd = index == tokens.endIndex
            if !atEnd {
                switch tokens[index] {
                case .openCurly, .openParen, .openSquare, .function: nesting += 1
                case .closeCurly, .closeParen, .closeSquare: nesting = max(0, nesting - 1)
                default: break
                }
            }
            if atEnd || (nesting == 0 && tokens[index] == .semicolon) {
                if start < index {
                    declarations += parseDeclaration(tokens[start..<index])
                    if declarations.count >= maxDeclarationsPerBlock { break }
                }
                start = index + 1
            }
            index += 1
        }
        return Array(declarations.prefix(maxDeclarationsPerBlock))
    }

    /// `name: value [!important]`.
    private static func parseDeclaration(_ tokens: ArraySlice<CSSToken>) -> [CSSDeclaration] {
        var rest = tokens.drop(while: \.isWhitespace)
        guard case .ident(let rawName)? = rest.first else { return [] }
        rest = rest.dropFirst().drop(while: \.isWhitespace)
        guard rest.first == .colon else { return [] }
        var value = trimmed(rest.dropFirst())
        var important = false
        if case .ident(let word)? = value.last, word.lowercased() == "important" {
            let beforeWord = trimmed(value.dropLast())
            if beforeWord.last == .delim("!") {
                important = true
                value = trimmed(beforeWord.dropLast())
            }
        }
        guard !value.isEmpty else { return [] }
        return expand(rawName.lowercased(), value: value).map { CSSDeclaration(property: $0.0, value: $0.1, important: important) }
    }

    static func trimmed(_ tokens: ArraySlice<CSSToken>) -> ArraySlice<CSSToken> {
        var result = tokens.drop(while: \.isWhitespace)
        while result.last == .whitespace { result = result.dropLast() }
        return result
    }

    // MARK: Properties

    /// The longhands a declaration sets; empty when it is invalid or not kept.
    static func expand(_ name: String, value: ArraySlice<CSSToken>) -> [(CSSProperty, CSSValue)] {
        if let wide = wideKeyword(value) {
            return longhands(of: name).map { ($0, wide) }
        }
        let parts = components(value)
        switch name {
        case "color":
            return color(parts).map { [(.color, $0)] } ?? []
        case "background-color":
            return color(parts).map { [(.backgroundColor, $0)] } ?? []
        case "background":
            return [(.backgroundColor, backgroundColor(value))]
        case "font-size":
            return parts.count == 1 ? fontSize(parts[0]).map { [(.fontSize, $0)] } ?? [] : []
        case "font-weight":
            return parts.count == 1 ? fontWeight(parts[0]).map { [(.fontWeight, $0)] } ?? [] : []
        case "font-style":
            return fontStyle(parts).map { [(.fontStyle, $0)] } ?? []
        case "font":
            return font(parts)
        case "text-decoration", "text-decoration-line":
            return decorationLines(parts, shorthand: name == "text-decoration").map { [(.textDecorationLine, $0)] } ?? []
        case "vertical-align":
            return parts.count == 1 ? verticalAlign(parts[0]).map { [(.verticalAlign, $0)] } ?? [] : []
        case "text-align":
            return parts.count == 1 ? textAlign(parts[0]).map { [(.textAlign, $0)] } ?? [] : []
        case "text-indent":
            return textIndent(parts).map { [(.textIndent, $0)] } ?? []
        case "margin-left", "margin-inline-start":
            return parts.count == 1 ? margin(parts[0]).map { [(.marginLeft, $0)] } ?? [] : []
        case "margin", "margin-inline":
            return leftOfBox(parts, name == "margin" ? 4 : 2, margin).map { [(.marginLeft, $0)] } ?? []
        case "padding-left", "padding-inline-start":
            return parts.count == 1 ? padding(parts[0]).map { [(.paddingLeft, $0)] } ?? [] : []
        case "padding", "padding-inline":
            return leftOfBox(parts, name == "padding" ? 4 : 2, padding).map { [(.paddingLeft, $0)] } ?? []
        case "border":
            return borderSide(parts, sides: [0, 1, 2, 3])
        case "border-width":
            return boxSides(parts, CSSProperty.borderWidths, borderWidth)
        case "border-style":
            return boxSides(parts, CSSProperty.borderStyles, borderStyle)
        case "border-color":
            return boxSides(parts, CSSProperty.borderColors) { color([$0]) }
        case "display":
            return display(parts).map { [(.display, $0)] } ?? []
        case "position":
            return position(parts).map { [(.position, $0)] } ?? []
        case "top", "bottom":
            return parts.count == 1 ? offset(parts[0]).map { [(name == "top" ? .top : .bottom, $0)] } ?? [] : []
        default:
            break
        }
        if let (sides, part) = borderSideName(name) {
            switch part {
            case nil: return borderSide(parts, sides: sides)
            case "width": return parts.count == 1 ? borderWidth(parts[0]).map { value in sides.map { (CSSProperty.borderWidths[$0], value) } } ?? [] : []
            case "style": return parts.count == 1 ? borderStyle(parts[0]).map { value in sides.map { (CSSProperty.borderStyles[$0], value) } } ?? [] : []
            case "color": return color(parts).map { value in sides.map { (CSSProperty.borderColors[$0], value) } } ?? []
            default: return []
            }
        }
        return []
    }

    /// The longhands a shorthand's CSS-wide keyword applies to.
    private static func longhands(of name: String) -> [CSSProperty] {
        switch name {
        case "color": return [.color]
        case "background-color", "background": return [.backgroundColor]
        case "font-size": return [.fontSize]
        case "font-weight": return [.fontWeight]
        case "font-style": return [.fontStyle]
        case "font": return [.fontStyle, .fontWeight, .fontSize]
        case "text-decoration", "text-decoration-line": return [.textDecorationLine]
        case "vertical-align": return [.verticalAlign]
        case "text-align": return [.textAlign]
        case "text-indent": return [.textIndent]
        case "margin-left", "margin-inline-start", "margin", "margin-inline": return [.marginLeft]
        case "padding-left", "padding-inline-start", "padding", "padding-inline": return [.paddingLeft]
        case "border": return CSSProperty.borderWidths + CSSProperty.borderStyles + CSSProperty.borderColors
        case "border-width": return CSSProperty.borderWidths
        case "border-style": return CSSProperty.borderStyles
        case "border-color": return CSSProperty.borderColors
        case "display": return [.display]
        case "position": return [.position]
        case "top": return [.top]
        case "bottom": return [.bottom]
        default:
            guard let (sides, part) = borderSideName(name) else { return [] }
            switch part {
            case nil: return sides.flatMap { [CSSProperty.borderWidths[$0], CSSProperty.borderStyles[$0], CSSProperty.borderColors[$0]] }
            case "width": return sides.map { CSSProperty.borderWidths[$0] }
            case "style": return sides.map { CSSProperty.borderStyles[$0] }
            case "color": return sides.map { CSSProperty.borderColors[$0] }
            default: return []
            }
        }
    }

    /// `border-left-color` -> ([3], "color"); logical sides as in left-to-right text.
    private static func borderSideName(_ name: String) -> ([Int], String?)? {
        let sides: [(String, [Int])] = [
            ("border-top", [0]), ("border-right", [1]), ("border-bottom", [2]), ("border-left", [3]),
            ("border-inline-start", [3]), ("border-inline-end", [1]), ("border-block-start", [0]),
            ("border-block-end", [2]), ("border-inline", [3, 1]), ("border-block", [0, 2]),
        ]
        for (prefix, indices) in sides where name.hasPrefix(prefix) {
            let rest = name.dropFirst(prefix.count)
            if rest.isEmpty { return (indices, nil) }
            if rest == "-width" || rest == "-style" || rest == "-color" { return (indices, String(rest.dropFirst())) }
        }
        return nil
    }

    // MARK: Component values

    /// Top-level component values: a function or a bracketed block stays one component;
    /// whitespace separates; commas and "/" are components of their own.
    static func components(_ tokens: ArraySlice<CSSToken>) -> [ArraySlice<CSSToken>] {
        var parts: [ArraySlice<CSSToken>] = []
        var index = tokens.startIndex
        while index < tokens.endIndex {
            switch tokens[index] {
            case .whitespace:
                index += 1
            case .function, .openParen, .openSquare, .openCurly:
                let start = index
                var depth = 0
                repeat {
                    switch tokens[index] {
                    case .function, .openParen, .openSquare, .openCurly: depth += 1
                    case .closeParen, .closeSquare, .closeCurly: depth -= 1
                    default: break
                    }
                    index += 1
                } while depth > 0 && index < tokens.endIndex
                parts.append(tokens[start..<index])
            default:
                parts.append(tokens[index...index])
                index += 1
            }
        }
        return parts
    }

    private static func wideKeyword(_ value: ArraySlice<CSSToken>) -> CSSValue? {
        guard value.count == 1, case .ident(let word)? = value.first else { return nil }
        switch word.lowercased() {
        case "inherit": return .inherit
        case "initial": return .initial
        case "unset", "revert", "revert-layer": return .unset
        default: return nil
        }
    }

    private static func keyword(_ part: ArraySlice<CSSToken>) -> String? {
        guard part.count == 1, case .ident(let word)? = part.first else { return nil }
        return word.lowercased()
    }

    /// A length or percentage. Absolute units become px (96 px to the inch); unitless zero is
    /// a length; other unitless numbers are not (standards mode).
    static func length(_ part: ArraySlice<CSSToken>, percent: Bool = true, negative: Bool = true) -> CSSLength? {
        guard part.count == 1, let token = part.first else { return nil }
        let result: CSSLength
        switch token {
        case .number(let value) where value == 0:
            result = .zero
        case .percentage(let value) where percent:
            result = CSSLength(value: value, unit: .percent)
        case .dimension(let value, let unit):
            switch unit {
            case "px": result = CSSLength(value: value, unit: .px)
            case "pt": result = CSSLength(value: value * 4 / 3, unit: .px)
            case "pc": result = CSSLength(value: value * 16, unit: .px)
            case "in": result = CSSLength(value: value * 96, unit: .px)
            case "cm": result = CSSLength(value: value * 96 / 2.54, unit: .px)
            case "mm": result = CSSLength(value: value * 96 / 25.4, unit: .px)
            case "q": result = CSSLength(value: value * 96 / 101.6, unit: .px)
            case "em": result = CSSLength(value: value, unit: .em)
            case "rem": result = CSSLength(value: value, unit: .rem)
            case "ex": result = CSSLength(value: value, unit: .ex)
            case "ch": result = CSSLength(value: value, unit: .ch)
            default: return nil
            }
        default:
            return nil
        }
        guard result.value.isFinite, abs(result.value) < 1e6, negative || result.value >= 0 else { return nil }
        return result
    }

    private static func color(_ parts: [ArraySlice<CSSToken>]) -> CSSValue? {
        guard parts.count == 1 else { return nil }
        if keyword(parts[0]) == "currentcolor" { return .currentColor }
        return CSSColor.parse(parts[0]).map(CSSValue.color)
    }

    /// The color of `background`'s last layer, or transparent: the shorthand resets it.
    private static func backgroundColor(_ value: ArraySlice<CSSToken>) -> CSSValue {
        let layers = components(value).split { $0.count == 1 && $0.first == .comma }
        for part in layers.last ?? [] {
            if keyword(part) == "currentcolor" { return .currentColor }
            if let color = CSSColor.parse(part) { return .color(color) }
        }
        return .color(.transparent)
    }

    /// CSS Fonts 4 §2.5: the absolute sizes, relative to a 16 px `medium`.
    static let absoluteSizes: [String: Double] = [
        "xx-small": 16 * 3 / 5, "x-small": 16 * 3 / 4, "small": 16 * 8 / 9, "medium": 16,
        "large": 16 * 6 / 5, "x-large": 16 * 3 / 2, "xx-large": 32, "xxx-large": 48,
    ]

    private static func fontSize(_ part: ArraySlice<CSSToken>) -> CSSValue? {
        if let word = keyword(part) {
            if let size = absoluteSizes[word] { return .length(CSSLength(value: size, unit: .px)) }
            if word == "larger" { return .length(CSSLength(value: 1.2, unit: .em)) }
            if word == "smaller" { return .length(CSSLength(value: 1 / 1.2, unit: .em)) }
            return nil
        }
        return length(part, negative: false).map(CSSValue.length)
    }

    /// `normal`, `bold`, `bolder`, `lighter` or a number from 1 to 1000 (CSS Fonts 4).
    private static func fontWeight(_ part: ArraySlice<CSSToken>) -> CSSValue? {
        if case .number(let value)? = part.first, part.count == 1 {
            return value >= 1 && value <= 1000 ? .weight(Int(value.rounded())) : nil
        }
        switch keyword(part) {
        case "normal": return .weight(400)
        case "bold": return .weight(700)
        case "bolder": return .keyword(.bolder)
        case "lighter": return .keyword(.lighter)
        default: return nil
        }
    }

    /// `normal`, `italic`, or `oblique` with an optional angle: slanted at any angle but 0.
    private static func fontStyle(_ parts: [ArraySlice<CSSToken>]) -> CSSValue? {
        guard let first = parts.first.flatMap(keyword) else { return nil }
        switch first {
        case "normal" where parts.count == 1: return .keyword(.normal)
        case "italic" where parts.count == 1: return .keyword(.italic)
        case "oblique" where parts.count == 1: return .keyword(.italic)
        case "oblique" where parts.count == 2:
            guard case .dimension(let angle, let unit)? = parts[1].first, parts[1].count == 1,
                  ["deg", "grad", "rad", "turn"].contains(unit), angle.isFinite
            else { return nil }
            return .keyword(angle == 0 ? .normal : .italic)
        default: return nil
        }
    }

    /// `font: [style || variant || weight || stretch]? size [/ line-height]? family`: the
    /// slant, the weight and the size; a slant or weight left out is reset to normal. The
    /// shorthand is valid only when all of it is.
    private static func font(_ parts: [ArraySlice<CSSToken>]) -> [(CSSProperty, CSSValue)] {
        var style = CSSValue.keyword(.normal)
        var weight = CSSValue.weight(400)
        var index = 0
        let stretches: Set<String> = [
            "ultra-condensed", "extra-condensed", "condensed", "semi-condensed", "semi-expanded", "expanded",
            "extra-expanded", "ultra-expanded",
        ]
        while index < parts.count, index < 4 {
            let part = parts[index]
            if let word = keyword(part) {
                if absoluteSizes[word] != nil || word == "larger" || word == "smaller" { break }
                switch word {
                case "normal", "small-caps": break
                case "italic", "oblique": style = .keyword(.italic)
                case "bold", "bolder", "lighter": weight = fontWeight(part) ?? weight
                default:
                    guard stretches.contains(word) else { return [] }
                }
            } else if case .number? = part.first, part.count == 1 {
                guard let number = fontWeight(part) else { return [] }
                weight = number
            } else {
                break
            }
            index += 1
        }
        guard index < parts.count, let size = fontSize(parts[index]) else { return [] }
        index += 1
        if index < parts.count, parts[index].first == .delim("/") {
            index += 2
        }
        // A family must follow.
        guard index < parts.count else { return [] }
        return [(.fontStyle, style), (.fontWeight, weight), (.fontSize, size)]
    }

    private static func decorationLines(_ parts: [ArraySlice<CSSToken>], shorthand: Bool) -> CSSValue? {
        var underline = false, lineThrough = false, sawLine = false
        for part in parts {
            switch keyword(part) {
            case "none":
                guard parts.count == 1 || shorthand else { return nil }
                sawLine = true
            case "underline": underline = true; sawLine = true
            case "line-through": lineThrough = true; sawLine = true
            case "overline", "blink", "spelling-error", "grammar-error": sawLine = true
            default:
                // The shorthand also takes a color, a style and a thickness.
                guard shorthand else { return nil }
            }
        }
        guard sawLine || shorthand else { return nil }
        return .decorationLines(underline: underline, lineThrough: lineThrough)
    }

    private static func verticalAlign(_ part: ArraySlice<CSSToken>) -> CSSValue? {
        switch keyword(part) {
        case "super": return .keyword(.superscript)
        case "sub": return .keyword(.subscript)
        case "baseline", "middle", "top", "bottom", "text-top", "text-bottom": return .keyword(.baseline)
        case nil: return length(part) != nil ? .keyword(.baseline) : nil
        default: return nil
        }
    }

    private static func textAlign(_ part: ArraySlice<CSSToken>) -> CSSValue? {
        switch keyword(part) {
        case "left", "-webkit-left", "-moz-left": .keyword(.left)
        case "right", "-webkit-right", "-moz-right": .keyword(.right)
        case "center", "-webkit-center", "-moz-center": .keyword(.center)
        case "justify", "justify-all": .keyword(.justify)
        case "start", "match-parent", "-webkit-auto": .keyword(.start)
        case "end": .keyword(.end)
        default: nil
        }
    }

    /// A length, with `hanging` (the first line is the one not indented) read as no indent.
    private static func textIndent(_ parts: [ArraySlice<CSSToken>]) -> CSSValue? {
        var amount: CSSLength?
        var hanging = false
        for part in parts {
            switch keyword(part) {
            case "hanging": hanging = true
            case "each-line": break
            default:
                guard amount == nil, let value = length(part) else { return nil }
                amount = value
            }
        }
        guard let amount else { return nil }
        return .length(hanging ? .zero : amount)
    }

    private static func margin(_ part: ArraySlice<CSSToken>) -> CSSValue? {
        if keyword(part) == "auto" { return .length(.zero) }
        return length(part).map(CSSValue.length)
    }

    private static func padding(_ part: ArraySlice<CSSToken>) -> CSSValue? {
        length(part, negative: false).map(CSSValue.length)
    }

    /// The left value of a 1-to-4-value box shorthand (`margin: 0 2em`), or of a 1-to-2-value
    /// logical one (`margin-inline`).
    private static func leftOfBox(
        _ parts: [ArraySlice<CSSToken>], _ maxCount: Int, _ parse: (ArraySlice<CSSToken>) -> CSSValue?
    ) -> CSSValue? {
        guard (1...maxCount).contains(parts.count) else { return nil }
        let values = parts.compactMap(parse)
        guard values.count == parts.count else { return nil }
        if maxCount == 2 { return values[0] }
        return values[[0, 1, 1, 3][parts.count - 1]]
    }

    /// A 1-to-4-value shorthand over top, right, bottom, left.
    private static func boxSides(
        _ parts: [ArraySlice<CSSToken>], _ properties: [CSSProperty], _ parse: (ArraySlice<CSSToken>) -> CSSValue?
    ) -> [(CSSProperty, CSSValue)] {
        guard (1...4).contains(parts.count) else { return [] }
        let values = parts.compactMap(parse)
        guard values.count == parts.count else { return [] }
        let order: [[Int]] = [[0, 0, 0, 0], [0, 1, 0, 1], [0, 1, 2, 1], [0, 1, 2, 3]]
        return zip(properties, order[values.count - 1]).map { ($0, values[$1]) }
    }

    private static func borderWidth(_ part: ArraySlice<CSSToken>) -> CSSValue? {
        switch keyword(part) {
        case "thin": return .length(CSSLength(value: 1, unit: .px))
        case "medium": return .length(CSSLength(value: 3, unit: .px))
        case "thick": return .length(CSSLength(value: 5, unit: .px))
        case nil: return length(part, percent: false, negative: false).map(CSSValue.length)
        default: return nil
        }
    }

    private static func borderStyle(_ part: ArraySlice<CSSToken>) -> CSSValue? {
        switch keyword(part) {
        case "none", "hidden": .keyword(.none)
        case "dotted", "dashed", "solid", "double", "groove", "ridge", "inset", "outset": .keyword(.visible)
        default: nil
        }
    }

    /// `border` and `border-<side>`: width, style and color in any order; what is left out
    /// is reset (medium, none, currentColor).
    private static func borderSide(_ parts: [ArraySlice<CSSToken>], sides: [Int]) -> [(CSSProperty, CSSValue)] {
        guard (1...3).contains(parts.count) else { return [] }
        var width: CSSValue?, style: CSSValue?, color: CSSValue?
        for part in parts {
            if width == nil, let value = borderWidth(part) {
                width = value
            } else if style == nil, let value = borderStyle(part) {
                style = value
            } else if color == nil, let value = self.color([part]) {
                color = value
            } else {
                return []
            }
        }
        return sides.flatMap { side -> [(CSSProperty, CSSValue)] in
            [
                (CSSProperty.borderWidths[side], width ?? .length(CSSLength(value: 3, unit: .px))),
                (CSSProperty.borderStyles[side], style ?? .keyword(.none)),
                (CSSProperty.borderColors[side], color ?? .currentColor),
            ]
        }
    }

    private static func position(_ parts: [ArraySlice<CSSToken>]) -> CSSValue? {
        guard parts.count == 1 else { return nil }
        switch keyword(parts[0]) {
        case "relative": return .keyword(.relative)
        case "static", "absolute", "fixed", "sticky", "-webkit-sticky": return .keyword(.none)
        default: return nil
        }
    }

    /// `top` or `bottom`: a length, a percentage or `auto`.
    private static func offset(_ part: ArraySlice<CSSToken>) -> CSSValue? {
        if keyword(part) == "auto" { return .keyword(.auto) }
        return length(part).map(CSSValue.length)
    }

    private static func display(_ parts: [ArraySlice<CSSToken>]) -> CSSValue? {
        guard let first = parts.first.flatMap(keyword), parts.count <= 3 else { return nil }
        switch first {
        case "none": return parts.count == 1 ? .keyword(.none) : nil
        case "inline", "inline-block", "inline-flex", "inline-grid", "inline-table", "contents", "ruby", "ruby-text",
             "ruby-base":
            return .keyword(.inline)
        case "block", "list-item", "table", "flex", "grid", "flow-root", "flow", "table-cell", "table-row",
             "table-caption", "table-row-group", "table-header-group", "table-footer-group", "-webkit-box", "box",
             "run-in":
            return .keyword(.block)
        default:
            return nil
        }
    }
}
