import CoreText
import UIKit

/// A font family the system has (PLAN 4.5 "font family (system list, font picker ...)"), as
/// the font list offers it: by the name the reader asks for (`ReaderFont.family`), shown
/// under the family's own localized name (苹方-简 for PingFang SC in Chinese) in its own
/// regular face, under the script it is made for (design-2 §5.3).
nonisolated struct InstalledFontFamily: Sendable, Hashable, Identifiable {
    /// `UIFont.familyName`: what `ReaderFont.family` holds.
    let name: String
    /// The family's name in the app's language, as the font gives it.
    let displayName: String
    /// The PostScript name of the face the family's name is shown in.
    let sampleFontName: String
    /// The Chinese script it is listed under; nil when it sets no Chinese.
    let script: AppleChineseFont.Script?

    var id: String { name }

    /// The installed families that set Chinese text, by their shown names: those whose
    /// regular face lists a Chinese language among the ones CoreText says it supports.
    /// Families of imported fonts (registered for the process, so iOS lists them too) are
    /// left out; the list has them apart. `matched`: Apple's families matched in this
    /// process, which `UIFont.familyNames` may still leave out (Heiti SC, seen in the iOS
    /// 27.2 simulator: its face resolves, its family is not listed). Off the main actor:
    /// every family is opened.
    @concurrent
    static func chinese(excluding excluded: Set<String>, matched: Set<String> = []) async -> [InstalledFontFamily] {
        Set(UIFont.familyNames).union(matched)
            .filter { !excluded.contains($0) && !$0.hasPrefix(".") }
            .compactMap { name -> InstalledFontFamily? in
                guard let family = InstalledFontFamily(name: name), family.script != nil else { return nil }
                return family
            }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// The family by `UIFont.familyName`; nil when the system has no such family (any more).
    init?(name: String) {
        let face = UIFont(descriptor: UIFontDescriptor(fontAttributes: [.family: name]), size: 17)
        guard face.familyName == name else { return nil }
        let font = CTFontCreateWithName(face.fontName as CFString, 17, nil)
        self.name = name
        displayName = CTFontCopyLocalizedName(font, kCTFontFamilyNameKey, nil).map { $0 as String } ?? name
        sampleFontName = face.fontName
        let languages = CTFontCopySupportedLanguages(font) as? [String] ?? []
        script = AppleChineseFonts.font(family: name)?.script ?? Self.script(languages: languages)
    }

    /// The script a family is listed under, from its language tags: Simplified for a
    /// simplified tag (zh-Hans, zh-CN …), for a family that sets both, and for a bare "zh"
    /// alone; Traditional for zh-Hant, zh-TW, zh-HK and zh-MO only. Apple's catalog families
    /// use the catalog's script instead.
    static func script(languages: [String]) -> AppleChineseFont.Script? {
        let tags = languages.map { $0.lowercased() }.filter { $0 == "zh" || $0.hasPrefix("zh-") }
        guard !tags.isEmpty else { return nil }
        let isTraditional = { (tag: String) -> Bool in
            let subtags = tag.split(separator: "-").dropFirst()
            return ["hant", "tw", "hk", "mo"].contains { subtags.contains(Substring($0)) }
        }
        let traditional = tags.contains(where: isTraditional)
        let simplified = tags.contains { $0 != "zh" && !isTraditional($0) }
        return simplified || !traditional ? .simplified : .traditional
    }
}
