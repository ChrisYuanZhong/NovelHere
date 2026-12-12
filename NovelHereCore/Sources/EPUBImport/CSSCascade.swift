import Foundation

/// An element's computed values of the properties kept (`CSSProperty`), resolved to absolute
/// numbers: px for sizes, colors with `currentColor` replaced.
struct CSSComputedStyle: Sendable, Hashable {
    // Inherited.
    var color = CSSColor.black
    var fontSize = CSSCascade.mediumFontSize
    /// 1...1000; 400 is normal, 700 bold.
    var fontWeight = 400
    /// Italic or oblique.
    var italic = false
    /// .left, .right, .center, .justify, .start or .end.
    var textAlign = CSSKeyword.start
    var textIndent = 0.0
    // Text decorations and raised or lowered text reach the descendants' text too.
    var underline = false
    var lineThrough = false
    /// .superscript, .subscript or .baseline.
    var position = CSSKeyword.baseline
    // Not inherited.
    /// .block, .inline or .none.
    var display = CSSKeyword.inline
    /// Left margin plus left padding, px.
    var inset = 0.0
    /// Top, right, bottom, left: drawn (a style other than none, a width above 0) and in what color.
    var borders = CSSBorders()
    var background = CSSColor.transparent
}

/// The four borders: the color of each one drawn, nil where none is. A plain value, so
/// computed styles copy without allocating.
struct CSSBorders: Sendable, Hashable {
    var top: CSSColor?
    var right: CSSColor?
    var bottom: CSSColor?
    var left: CSSColor?

    /// 0 top, 1 right, 2 bottom, 3 left.
    subscript(side: Int) -> CSSColor? {
        get { [top, right, bottom, left][side] }
        set {
            switch side {
            case 0: top = newValue
            case 1: right = newValue
            case 2: bottom = newValue
            default: left = newValue
            }
        }
    }
}

/// The style sheets that apply to one document, in cascade order: each linked or embedded
/// sheet after the sheets it imports, in document order.
struct CSSCascade {
    struct Sheet {
        let sheet: CSSStyleSheet
        /// Rules from this index on are past the document's cap.
        let limit: Int
    }

    private(set) var sheets: [Sheet] = []
    private(set) var usesAttributes = false
    /// The ids some selector names: only these decide an element's style.
    private(set) var referencedIDs: Set<String> = []
    private(set) var usesChildPositions = false
    private var size = 0
    private var ruleCount = 0
    private var importCount = 0
    /// Style sheet text handed to `add`, kept or not.
    private var offeredSize = 0

    /// CSS's `medium`, which `em` and the size keywords are measured from.
    static let mediumFontSize = 16.0
    /// What a percentage of the line's width is taken against: about a phone's page.
    static let assumedLineWidth = 30 * mediumFontSize
    /// Most style sheet text one document applies.
    static let maxSize = 4 * 1024 * 1024
    /// Most rules one document applies.
    static let maxRules = 20_000
    /// `@import` chains are followed this deep, ...
    static let maxImportDepth = 4
    /// ... and at most this many imports per document.
    static let maxImports = 32

    /// The document has been offered as much style sheet text as it applies: no more sheets
    /// are asked for (so none are parsed) for it, whether or not the earlier ones were kept.
    var isSaturated: Bool {
        offeredSize >= Self.maxSize || ruleCount >= Self.maxRules
    }

    /// Adds a sheet, after the sheets it imports (`importedSheet` gives an imported sheet by
    /// its href, relative to the importing sheet). Sheets past the caps are left out, and an
    /// import cycle is cut.
    mutating func add(
        _ sheet: CSSStyleSheet, name: String?, importedSheet: (_ href: String, _ from: String?) -> (CSSStyleSheet, String?)?
    ) {
        var visiting: Set<String> = []
        add(sheet, name: name, depth: 0, visiting: &visiting, importedSheet: importedSheet)
    }

    private mutating func add(
        _ sheet: CSSStyleSheet, name: String?, depth: Int, visiting: inout Set<String>,
        importedSheet: (_ href: String, _ from: String?) -> (CSSStyleSheet, String?)?
    ) {
        if let name {
            guard !visiting.contains(name) else { return }
            visiting.insert(name)
        }
        defer { if let name { visiting.remove(name) } }
        offeredSize += sheet.size
        if depth < Self.maxImportDepth {
            for href in sheet.imports where importCount < Self.maxImports && !isSaturated {
                importCount += 1
                if let (imported, importedName) = importedSheet(href, name) {
                    add(imported, name: importedName, depth: depth + 1, visiting: &visiting, importedSheet: importedSheet)
                }
            }
        }
        guard size + sheet.size <= Self.maxSize, ruleCount < Self.maxRules, !sheet.rules.isEmpty else { return }
        let limit = min(sheet.rules.count, Self.maxRules - ruleCount)
        size += sheet.size
        ruleCount += limit
        sheets.append(Sheet(sheet: sheet, limit: limit))
        usesAttributes = usesAttributes || sheet.usesAttributes
        referencedIDs.formUnion(sheet.referencedIDs)
        usesChildPositions = usesChildPositions || sheet.usesChildPositions
    }

    /// A matched rule: its declarations and where it stands in the cascade.
    struct Match {
        let declarations: [CSSDeclaration]
        let specificity: Int
        let order: Int
    }

    /// Selector matching steps one document may take. The test book's chapters each style
    /// fully within 2,000 (elements alike share one match); a sheet made to be slow is cut
    /// off after some milliseconds, and its document goes without the sheets
    /// (`ContentConverter`). A step is a compound selector tried, a `:not()` argument, or an
    /// attribute test and every 64 bytes it compares.
    static let matchBudget = 1_000_000

    /// The rules matching the last element of `path`, from the weakest to the strongest
    /// (specificity, then source order). Every rule tried spends at least a step of `budget`;
    /// once it is spent, nothing matches.
    func matches(_ path: [CSSElement], scratch: inout [Int], budget: inout Int) -> [Match] {
        guard let element = path.last, budget > 0 else { return [] }
        var result: [Match] = []
        for (position, entry) in sheets.enumerated() {
            scratch.removeAll(keepingCapacity: true)
            entry.sheet.candidates(for: element, limit: entry.limit, into: &scratch)
            for index in scratch {
                let rule = entry.sheet.rules[index]
                guard rule.selector.matches(path, budget: &budget) else { continue }
                result.append(Match(
                    declarations: entry.sheet.declarationBlocks[rule.block], specificity: rule.selector.specificity,
                    order: position * 1_000_000 + index))
            }
        }
        result.sort { $0.specificity != $1.specificity ? $0.specificity < $1.specificity : $0.order < $1.order }
        return result
    }

    // MARK: Computed values

    /// The element's computed style: the winning declarations (user agent defaults, then
    /// presentational hints, the sheets' rules, the `style` attribute, and the `!important`
    /// ones on top) applied over what it inherits from `parent`.
    static func compute(
        parent: CSSComputedStyle, rootFontSize: Double, isBlock: Bool, userAgent: [CSSDeclaration],
        hints: [CSSDeclaration], matches: [Match], inline: [CSSDeclaration]
    ) -> CSSComputedStyle {
        var winners = [CSSValue?](repeating: nil, count: CSSProperty.allCases.count)
        func apply(_ declarations: [CSSDeclaration], important: Bool) {
            for declaration in declarations where declaration.important == important {
                winners[declaration.property.rawValue] = declaration.value
            }
        }
        apply(userAgent, important: false)
        apply(hints, important: false)
        for match in matches { apply(match.declarations, important: false) }
        apply(inline, important: false)
        for match in matches { apply(match.declarations, important: true) }
        apply(inline, important: true)
        return resolve(winners, parent: parent, rootFontSize: rootFontSize, isBlock: isBlock)
    }

    private static func resolve(
        _ winners: [CSSValue?], parent: CSSComputedStyle, rootFontSize: Double, isBlock: Bool
    ) -> CSSComputedStyle {
        var style = CSSComputedStyle()
        style.color = parent.color
        style.fontSize = parent.fontSize
        style.fontWeight = parent.fontWeight
        style.italic = parent.italic
        style.textAlign = parent.textAlign
        style.textIndent = parent.textIndent
        style.underline = parent.underline
        style.lineThrough = parent.lineThrough
        style.position = parent.position
        style.display = isBlock ? .block : .inline

        func value(_ property: CSSProperty) -> CSSValue? { winners[property.rawValue] }

        // Font size first: `em` everywhere else is measured against it.
        switch value(.fontSize) {
        case .length(let length)?:
            style.fontSize = absolute(length, em: parent.fontSize, root: rootFontSize, percentOf: parent.fontSize)
        case .initial?: style.fontSize = mediumFontSize
        default: break
        }
        style.fontSize = style.fontSize.clamped(to: 0...10_000)

        switch value(.color) {
        case .color(let color)?: style.color = color
        case .initial?: style.color = .black
        default: break   // inherit, unset and currentColor: the parent's
        }

        switch value(.fontWeight) {
        case .weight(let weight)?: style.fontWeight = weight
        case .keyword(.bolder)?: style.fontWeight = bolder(parent.fontWeight)
        case .keyword(.lighter)?: style.fontWeight = lighter(parent.fontWeight)
        case .initial?: style.fontWeight = 400
        default: break   // inherit and unset: the parent's
        }

        switch value(.fontStyle) {
        case .keyword(.italic)?: style.italic = true
        case .keyword(.normal)?, .initial?: style.italic = false
        default: break
        }

        switch value(.textAlign) {
        case .keyword(let keyword)?: style.textAlign = keyword
        case .initial?: style.textAlign = .start
        default: break
        }

        switch value(.textIndent) {
        case .length(let length)?:
            style.textIndent = absolute(length, em: style.fontSize, root: rootFontSize, percentOf: assumedLineWidth)
        case .initial?: style.textIndent = 0
        default: break
        }

        if case .decorationLines(let underline, let lineThrough)? = value(.textDecorationLine) {
            style.underline = style.underline || underline
            style.lineThrough = style.lineThrough || lineThrough
        }

        switch value(.verticalAlign) {
        case .keyword(.superscript)?: style.position = .superscript
        case .keyword(.subscript)?: style.position = .subscript
        default: break   // baseline: wherever the parent's text is
        }

        switch value(.display) {
        case .keyword(let keyword)?: style.display = keyword
        case .inherit?: style.display = parent.display
        case .initial?, .unset?: style.display = .inline
        default: break
        }

        // Inline text moved up or down by a good part of its size, as normalize.css raises
        // `sup` and lowers `sub` (`position: relative; vertical-align: baseline; top: -0.5em`),
        // is drawn raised or lowered. `top` wins over `bottom`; a percentage of the unknown
        // containing block moves nothing.
        if !isBlock, style.display == .inline, style.position == .baseline,
           case .keyword(.relative)? = value(.position) {
            func offset(_ property: CSSProperty) -> Double? {
                guard case .length(let length)? = value(property), length.unit != .percent else { return nil }
                return absolute(length, em: style.fontSize, root: rootFontSize, percentOf: 0)
            }
            if let raise = offset(.top).map({ -$0 }) ?? offset(.bottom) {
                if raise >= minimumShift * style.fontSize {
                    style.position = .superscript
                } else if raise <= -minimumShift * style.fontSize {
                    style.position = .subscript
                }
            }
        }

        func length(_ property: CSSProperty) -> Double {
            guard case .length(let length)? = value(property) else { return 0 }
            return absolute(length, em: style.fontSize, root: rootFontSize, percentOf: assumedLineWidth)
        }
        style.inset = length(.marginLeft) + length(.paddingLeft)

        for side in 0..<4 {
            guard case .keyword(.visible)? = value(CSSProperty.borderStyles[side]) else { continue }
            let width: Double
            switch value(CSSProperty.borderWidths[side]) {
            case .length(let length)?:
                width = absolute(length, em: style.fontSize, root: rootFontSize, percentOf: 0)
            default:
                width = 3   // medium
            }
            guard width > 0 else { continue }
            switch value(CSSProperty.borderColors[side]) {
            case .color(let color)?: style.borders[side] = color
            default: style.borders[side] = style.color
            }
        }

        switch value(.backgroundColor) {
        case .color(let color)?: style.background = color
        case .currentColor?: style.background = style.color
        default: break
        }
        return style
    }

    /// Share of its size inline text must be moved by to count as raised or lowered: a nudge
    /// of a pixel or two is not.
    static let minimumShift = 0.2

    static func absolute(_ length: CSSLength, em: Double, root: Double, percentOf base: Double) -> Double {
        let result: Double
        switch length.unit {
        case .px: result = length.value
        case .em: result = length.value * em
        case .rem: result = length.value * root
        // Without the font's metrics, both are taken as half an em.
        case .ex, .ch: result = length.value * em / 2
        case .percent: result = length.value * base / 100
        }
        return result.isFinite ? result : 0
    }

    /// CSS Fonts 4 §2.2: what `bolder` makes of the parent's weight.
    static func bolder(_ weight: Int) -> Int {
        weight < 350 ? 400 : weight < 550 ? 700 : max(weight, 900)
    }

    /// CSS Fonts 4 §2.2: what `lighter` makes of the parent's weight.
    static func lighter(_ weight: Int) -> Int {
        weight < 100 ? weight : weight < 550 ? 100 : weight < 750 ? 400 : 700
    }
}

// MARK: Defaults

/// What a browser's own style sheet does to the elements whose look carries meaning, and
/// the presentational attributes and elements of old HTML (MOBI 6 books and old EPUBs),
/// which count as author styles of the lowest specificity (CSS 2.1 §6.4.4).
enum HTMLPresentation {
    private static func declaration(_ property: CSSProperty, _ value: CSSValue) -> CSSDeclaration {
        CSSDeclaration(property: property, value: value, important: false)
    }

    private static let italic = [declaration(.fontStyle, .keyword(.italic))]
    private static let bolder = [declaration(.fontWeight, .keyword(.bolder))]
    private static let underline = [declaration(.textDecorationLine, .decorationLines(underline: true, lineThrough: false))]
    private static let lineThrough = [declaration(.textDecorationLine, .decorationLines(underline: false, lineThrough: true))]

    /// The user agent's defaults for an element. Headings get nothing: the reader sets them
    /// in its own heading style. Links get nothing either: the reader draws them as text.
    /// The slants and weights a browser gives make the book's own italic and bold where no
    /// element's emphasis or strong already covers the text (`BookStyleRuns`); emphasis and
    /// strong are the elements' whatever a style says.
    static func userAgentDefaults(_ name: String) -> [CSSDeclaration] {
        switch name {
        case "em", "i", "cite", "var", "dfn", "address": return italic
        case "b", "strong": return bolder
        case "th": return [declaration(.fontWeight, .weight(700)), declaration(.textAlign, .keyword(.center))]
        case "u", "ins": return underline
        case "s", "strike", "del": return lineThrough
        case "sup": return [declaration(.verticalAlign, .keyword(.superscript))]
        case "sub": return [declaration(.verticalAlign, .keyword(.subscript))]
        case "big": return [declaration(.fontSize, .length(CSSLength(value: 1.2, unit: .em)))]
        case "small": return [declaration(.fontSize, .length(CSSLength(value: 1 / 1.2, unit: .em)))]
        case "center": return [declaration(.textAlign, .keyword(.center))]
        default: return []
        }
    }

    /// `align` on blocks and table cells; `<font color size>`. A table's `align` places the
    /// table (HTML's rendering rules give it auto margins) and a caption's places the caption:
    /// neither aligns their text.
    static func hints(_ name: String, attribute: (String) -> String?) -> [CSSDeclaration] {
        var result: [CSSDeclaration] = []
        switch name {
        case "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "td", "th", "tr", "thead", "tbody", "tfoot", "center",
             "blockquote", "li", "dd", "dt":
            if let align = attribute("align") {
                switch align.trimmingCharacters(in: .whitespaces).lowercased() {
                case "center", "middle": result.append(declaration(.textAlign, .keyword(.center)))
                case "right": result.append(declaration(.textAlign, .keyword(.right)))
                case "left": result.append(declaration(.textAlign, .keyword(.left)))
                case "justify": result.append(declaration(.textAlign, .keyword(.justify)))
                default: break
                }
            }
        case "font":
            if let value = attribute("color"), let color = CSSColor.parseLegacy(value) {
                result.append(declaration(.color, .color(color)))
            }
            if let value = attribute("size"), let size = fontSize(legacy: value) {
                result.append(declaration(.fontSize, .length(CSSLength(value: size, unit: .px))))
            }
        default:
            break
        }
        return result
    }

    /// HTML's `<font size>`: 1...7, or relative to 3 with a sign, as the CSS sizes x-small
    /// to xxx-large.
    static func fontSize(legacy value: String) -> Double? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.unicodeScalars.first else { return nil }
        let sign = first == "+" ? 1 : first == "-" ? -1 : 0
        let digits = trimmed.unicodeScalars.dropFirst(sign == 0 ? 0 : 1).prefix { $0.properties.numericType != nil && $0.isASCII }
        guard !digits.isEmpty, digits.count <= 3, let number = Int(String(String.UnicodeScalarView(digits))) else { return nil }
        let size = min(max(sign == 0 ? number : 3 + sign * number, 1), 7)
        let keywords = ["x-small", "small", "medium", "large", "x-large", "xx-large", "xxx-large"]
        return CSSDeclarationParser.absoluteSizes[keywords[size - 1]]
    }
}
