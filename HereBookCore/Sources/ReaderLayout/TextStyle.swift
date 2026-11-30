import CoreGraphics
import CoreModel
import CoreText
import Foundation

/// The type a chapter is set in, resolved from the reader's appearance (PLAN 4.5
/// "Appearance": font, size, line and paragraph spacing, first-line indent, justification,
/// the theme's text colour), the font scale, the chapter's language (`TextLanguage`) and the
/// system's Bold Text setting, which sets the body one weight heavier as it does the
/// system's own text.
///
/// Values for Chinese text, as the first listening build's reader set them: headings step
/// up from the body as h1 ... h6 (1.4, 1.25, 1.12, 1.05, 1, 1 times) and are bold where the
/// font has a bold; spacings are whole points.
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

    static let headingScales: [CGFloat] = [1.4, 1.25, 1.12, 1.05, 1, 1]

    init(appearance: ReaderAppearance, palette: ReaderPalette, fontScale: Double, language: String?, boldText: Bool = false) {
        let size = CGFloat(appearance.fontSize * (fontScale.isFinite && fontScale > 0 ? fontScale : 1))
        self.language = language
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
    /// zh-HK ...); nil for any other language, or none.
    static func chineseFaceName(for language: String?) -> String? {
        guard let language else { return nil }
        let tag = Locale.Language(identifier: language)
        guard tag.languageCode == .chinese else { return nil }
        let script = Locale.Language(identifier: tag.maximalIdentifier).script
        return script == .hanTraditional ? "PingFangTC-Regular" : "PingFangSC-Regular"
    }

    /// The face of the same family one weight above this one's (regular to medium, medium
    /// to semibold ...), else its bold, else the font itself: what Bold Text asks of body
    /// text.
    static func oneWeightHeavier(_ font: CTFont) -> CTFont {
        FontVariants.variant("heavier", of: font) { findOneWeightHeavier(font) }
    }

    private static func findOneWeightHeavier(_ font: CTFont) -> CTFont {
        let weight = weight(of: font)
        guard let heavier = standardWeights.first(where: { $0 > weight + 0.01 }) else { return font }
        let family = CTFontCopyFamilyName(font) as String
        let traits = [kCTFontTraitsAttribute: [kCTFontWeightTrait: heavier]] as CFDictionary
        // A named face keeps its name in its own descriptor, so the family is asked first;
        // the system's UI font answers only through its own.
        let candidates = [
            CTFontDescriptorCreateWithAttributes(
                [kCTFontFamilyNameAttribute: family, kCTFontTraitsAttribute: [kCTFontWeightTrait: heavier]] as CFDictionary),
            CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(font), traits),
        ]
        for descriptor in candidates {
            let matched = CTFontCreateWithFontDescriptor(descriptor, CTFontGetSize(font), nil)
            if CTFontCopyFamilyName(matched) as String == family, Self.weight(of: matched) > weight + 0.01 { return matched }
        }
        return adding(.traitBold, to: font)
    }

    private static func weight(of font: CTFont) -> Double {
        let traits = CTFontCopyTraits(font) as? [CFString: Any] ?? [:]
        return (traits[kCTFontWeightTrait] as? NSNumber)?.doubleValue ?? 0
    }

    /// CoreText's weights from regular up: medium, semibold, bold, heavy, black.
    static let standardWeights: [Double] = [0.23, 0.3, 0.4, 0.56, 0.62]

    /// The same font with a trait (bold, italic), or the font itself when it has no such
    /// face: most Chinese fonts have no italic, so emphasis stays upright.
    static func adding(_ trait: CTFontSymbolicTraits, to font: CTFont) -> CTFont {
        FontVariants.variant("traits \(trait.rawValue)", of: font) {
            let traits = CTFontGetSymbolicTraits(font).union(trait)
            return CTFontCreateCopyWithSymbolicTraits(font, 0, nil, traits, traits) ?? font
        }
    }
}

extension ReaderColor {
    /// The colour in sRGB.
    var cgColor: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }
}
