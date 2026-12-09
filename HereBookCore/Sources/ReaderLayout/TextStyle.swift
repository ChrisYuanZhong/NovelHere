import CoreGraphics
import CoreModel
import CoreText
import Foundation

/// The type a chapter is set in, resolved from the reader's appearance (PLAN 4.5
/// "Appearance": font, size, line and paragraph spacing, first-line indent, justification,
/// the theme's text color), the font scale, the chapter's language (`TextLanguage`) and the
/// system's Bold Text setting, which sets the body one weight heavier as it does the
/// system's own text.
///
/// Values for Chinese text, as the first listening build's reader set them: headings step
/// up from the body as h1 ... h6 (1.4, 1.25, 1.12, 1.05, 1, 1 times) and are bold where the
/// font has a bold; spacings are whole points.
///
/// The book's own formatting (decision 70, `BookFormatting`) is set from it too: its colors
/// fitted to the palette at the contrast Increase Contrast asks for, its sizes relative to
/// the body's, its set-off blocks inset by the measures below (in em of the body, whole
/// points).
struct TextStyle {
    let body: CTFont
    /// h1 ... h6.
    let headings: [CTFont]
    /// The body font's PostScript name: which face the appearance came to (an imported font
    /// that is not registered yet falls back to the system's), part of the layout's identity.
    let fontName: String
    let textColor: CGColor
    let lineSpacing: CGFloat
    let paragraphSpacing: CGFloat
    /// The first line of every body paragraph; 0 for none.
    let firstLineIndent: CGFloat
    let justifies: Bool
    /// BCP 47 tag, e.g. "zh-CN"; nil leaves line breaking and glyph forms to the system.
    let language: String?
    /// The body's size in points: what the book's sizes are relative to, and the em of the
    /// blocks' measures.
    let bodySize: CGFloat
    /// The theme's colors, which the book's colors are fitted to.
    let palette: ReaderPalette
    /// The book's formatting is drawn (`ReaderAppearance.showsBookFormatting`).
    let showsBookFormatting: Bool
    /// Increase Contrast is on: the book's colors are fitted to 7:1 rather than 4.5:1.
    let increasedContrast: Bool
    /// The language is written right to left: a block's rule is on the right, and trailing
    /// alignment is to the left. The paragraphs the book sets off or aligns to the trailing
    /// side are set in this direction, whatever their first letter (`BookFormatting`).
    let isRightToLeft: Bool

    static let headingScales: [CGFloat] = [1.4, 1.25, 1.12, 1.05, 1, 1]

    init(
        appearance: ReaderAppearance, palette: ReaderPalette, fontScale: Double, language: String?, boldText: Bool = false,
        increasedContrast: Bool = false
    ) {
        let size = CGFloat(appearance.fontSize * (fontScale.isFinite && fontScale > 0 ? fontScale : 1))
        self.language = language
        bodySize = size
        self.palette = palette
        showsBookFormatting = appearance.showsBookFormatting
        self.increasedContrast = increasedContrast
        isRightToLeft = language.map { Locale.Language(identifier: $0).characterDirection == .rightToLeft } ?? false
        let regular = Self.font(appearance.font, size: size, language: language)
        body = boldText ? Self.oneWeightHeavier(regular) : regular
        headings = Self.headingScales.map { scale in
            let font = Self.font(appearance.font, size: (size * scale).rounded(), language: language)
            return Self.adding(.traitBold, to: font)
        }
        fontName = CTFontCopyPostScriptName(body) as String
        textColor = palette.text.cgColor
        lineSpacing = (size * appearance.lineSpacing).rounded()
        paragraphSpacing = (size * appearance.paragraphSpacing).rounded()
        firstLineIndent = appearance.indentsFirstLine ? size * ReaderAppearance.firstLineIndentEm : 0
        justifies = appearance.justifies
    }

    func heading(level: Int) -> CTFont {
        headings[min(max(level, 1), headings.count) - 1]
    }

    // MARK: - The book's blocks (decision 70)

    // In a column too narrow for them (a large size, blocks one in another) the insets, the
    // rule's place and width and the first-line indent inside blocks are scaled down
    // (`ChapterText.blockScale(columnWidth:)`).

    /// How far a quotation's text is inset from the leading edge.
    var quoteInset: CGFloat { (bodySize * 1.5).rounded() }
    /// How far a box's text is inset from both edges of the box, which spans the column.
    var boxInset: CGFloat { bodySize.rounded() }
    /// Room between a box's edge and its first and last lines; the paragraphs around it
    /// are set this much further away.
    var boxPadding: CGFloat { (bodySize * 0.5).rounded() }
    /// The corners of a box.
    var boxCornerRadius: CGFloat { (bodySize * 0.4).rounded() }
    /// A box's frame, when the book draws one.
    static let boxFrameWidth: CGFloat = 1
    /// A quotation's rule: from the block's leading edge, and how thick.
    var quoteRuleOffset: CGFloat { (bodySize * 0.3).rounded() }
    var quoteRuleWidth: CGFloat { max((bodySize * 0.12).rounded(), 2) }

    /// The appearance's font at `size`: the system font, a family the system has, or an
    /// imported face by PostScript name; the system font when that is not available (an
    /// imported font not registered yet, a family since removed).
    static func font(_ font: ReaderFont, size: CGFloat, language: String?) -> CTFont {
        let system = systemFont(size: size, language: language)
        switch font {
        case .system:
            return system
        case .family(let name):
            let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: name] as CFDictionary)
            let matched = CTFontCreateWithFontDescriptor(descriptor, size, nil)
            return CTFontCopyFamilyName(matched) as String == name ? matched : system
        case .imported(let postScriptName):
            let matched = CTFontCreateWithName(postScriptName as CFString, size, nil)
            return CTFontCopyPostScriptName(matched) as String == postScriptName ? matched : system
        }
    }

    /// The system's font for the book's language. A Chinese book is set in PingFang, the
    /// face the system font falls back to for Han characters, taken whole: the system font
    /// has Latin forms of “ ” ‘ ’ and would draw them in Chinese text, so the punctuation
    /// would look Latin beside the Han characters around it.
    static func systemFont(size: CGFloat, language: String?) -> CTFont {
        if let name = chineseFaceName(for: language) {
            let font = CTFontCreateWithName(name as CFString, size, nil)
            if CTFontCopyPostScriptName(font) as String == name { return font }
        }
        return CTFontCreateUIFontForLanguage(.system, size, language as CFString?)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
    }

    /// PingFang SC for simplified Chinese, PingFang TC for traditional (zh-Hant, zh-TW,
    /// zh-HK, yue, lzh ...); nil for any other language, or none. Every Chinese language
    /// written in Han characters counts (`isChinese(_:)`), its script the tag's own or the
    /// one it is most likely written in.
    static func chineseFaceName(for language: String?) -> String? {
        guard let language else { return nil }
        let tag = Locale.Language(identifier: language)
        guard isChinese(tag) else { return nil }
        let script = tag.script ?? Locale.Language(identifier: tag.maximalIdentifier).script
        return script == .hanTraditional ? "PingFangTC-Regular" : "PingFangSC-Regular"
    }

    /// Chinese ("zh"), or one of the languages ISO 639-3 files under it (Cantonese,
    /// Classical Chinese, Wu, Min Nan, Hakka, Mandarin, Gan, Xiang, Jin ...), unless the tag
    /// names a script other than Han ("nan-Latn": Pe̍h-ōe-jī).
    static func isChinese(_ tag: Locale.Language) -> Bool {
        guard tag.languageCode == .chinese || tag.languageCode.map({ chineseLanguages.contains($0.identifier) }) == true
        else { return false }
        guard let script = tag.script else { return true }
        return script == .hanSimplified || script == .hanTraditional || script.identifier == "Hani"
    }

    /// The individual languages of the "zh" macrolanguage (ISO 639-3), and Classical Chinese.
    private static let chineseLanguages: Set<String> = [
        "cdo", "cjy", "cmn", "cnp", "cpx", "csp", "czh", "czo", "gan", "hak", "hsn", "lzh", "mnp", "nan", "wuu", "yue",
    ]

    /// The face of the same family one weight above this one's (regular to medium, medium
    /// to semibold ...), else its bold, else the font itself: what Bold Text asks of body
    /// text.
    static func oneWeightHeavier(_ font: CTFont) -> CTFont {
        FontVariants.variant("heavier", of: font) { findOneWeightHeavier(font) }
    }

    private static func findOneWeightHeavier(_ font: CTFont) -> CTFont {
        let weight = weight(of: font)
        guard standardWeights.contains(where: { $0 > weight + 0.01 }) else { return font }
        return heavierFace(of: font, atLeast: 0) ?? adding(.traitBold, to: font)
    }

    /// The face of the font's family at the first of `standardWeights` above its own weight
    /// and at least `minimum`, slanted if the font is; nil when the family has none heavier.
    private static func heavierFace(of font: CTFont, atLeast minimum: Double) -> CTFont? {
        let weight = weight(of: font)
        guard let heavier = standardWeights.first(where: { $0 > weight + 0.01 && $0 > minimum - 0.01 }) else { return nil }
        let family = CTFontCopyFamilyName(font) as String
        let isItalic = CTFontGetSymbolicTraits(font).contains(.traitItalic)
        var traits: [CFString: Any] = [kCTFontWeightTrait: heavier]
        if isItalic { traits[kCTFontSymbolicTrait] = CTFontSymbolicTraits.traitItalic.rawValue }
        // A named face keeps its name in its own descriptor, so the family is asked first;
        // the system's UI font answers only through its own.
        let candidates = [
            CTFontDescriptorCreateWithAttributes(
                [kCTFontFamilyNameAttribute: family, kCTFontTraitsAttribute: traits] as CFDictionary),
            CTFontDescriptorCreateCopyWithAttributes(
                CTFontCopyFontDescriptor(font), [kCTFontTraitsAttribute: traits] as CFDictionary),
        ]
        for descriptor in candidates {
            let matched = CTFontCreateWithFontDescriptor(descriptor, CTFontGetSize(font), nil)
            if CTFontCopyFamilyName(matched) as String == family, Self.weight(of: matched) > weight + 0.01,
               CTFontGetSymbolicTraits(matched).contains(.traitItalic) == isItalic {
                return matched
            }
        }
        return nil
    }

    private static func weight(of font: CTFont) -> Double {
        let traits = CTFontCopyTraits(font) as? [CFString: Any] ?? [:]
        return (traits[kCTFontWeightTrait] as? NSNumber)?.doubleValue ?? 0
    }

    /// CoreText's weights from regular up: medium, semibold, bold, heavy, black.
    static let standardWeights: [Double] = [0.23, 0.3, 0.4, 0.56, 0.62]
    private static let boldWeight = 0.4

    /// The same font with a trait (bold, italic), or the font itself when it has no such
    /// face: most Chinese fonts have no italic, so emphasis stays upright.
    ///
    /// Bold on a face lighter than bold is heavier than it whenever the family has a heavier
    /// face. CoreText's answer is that for most fonts, but for the system font at medium or
    /// semibold (the body under Bold Text) it is the font itself; then the family's bold is
    /// taken. A face already bold (a heading's) stays as CoreText answers.
    static func adding(_ trait: CTFontSymbolicTraits, to font: CTFont) -> CTFont {
        FontVariants.variant("traits \(trait.rawValue)", of: font) {
            let traits = CTFontGetSymbolicTraits(font).union(trait)
            let added = CTFontCreateCopyWithSymbolicTraits(font, 0, nil, traits, traits) ?? font
            let weight = weight(of: font)
            guard trait.contains(.traitBold), weight < boldWeight - 0.01, Self.weight(of: added) <= weight + 0.01 else {
                return added
            }
            return heavierFace(of: font, atLeast: boldWeight) ?? added
        }
    }
}

extension ReaderColor {
    /// The color in sRGB.
    var cgColor: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }
}
