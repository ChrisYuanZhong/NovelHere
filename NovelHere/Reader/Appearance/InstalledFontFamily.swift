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

    let languages: [String]

    /// Families of imported fonts (registered for the process, so iOS lists them too) are
    /// left out; the list has them apart. `matched`: Apple's families matched in this
    /// process, which `UIFont.familyNames` may still leave out (Heiti SC, seen in the iOS
    /// 27.2 simulator: its face resolves, its family is not listed). Off the main actor:
    /// every family is opened.
    @concurrent
    static func available(excluding excluded: Set<String>, matched: Set<String> = []) async -> [InstalledFontFamily] {
        Set(UIFont.familyNames).union(matched)
            .filter { !excluded.contains($0) && !$0.hasPrefix(".") }
            .compactMap { InstalledFontFamily(name: $0) }
    }

    /// The family by `UIFont.familyName`; nil when the system has no such family (any more).
    init?(name: String) {
        let face = UIFont(descriptor: UIFontDescriptor(fontAttributes: [.family: name]), size: 17)
        guard face.familyName == name else { return nil }
        let font = CTFontCreateWithName(face.fontName as CFString, 17, nil)
        self.name = name
        if (Bundle.main.preferredLocalizations.first ?? "en").hasPrefix("zh") {
            displayName = AppleChineseFonts.appleFont(family: name)?.displayName
                ?? CTFontCopyLocalizedName(font, kCTFontFamilyNameKey, nil).map { $0 as String } ?? name
        } else {
            displayName = name
        }
        sampleFontName = face.fontName
        languages = CTFontCopySupportedLanguages(font) as? [String] ?? []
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

/// A family is listed once. Chinese catalog families retain their script even
/// when their Latin glyphs also qualify them for the English list.
nonisolated struct FontLanguageOrder {
    let app: String
    let book: String?
    private let preferredGroups: [String]

    init(app: String, book: String?) {
        let appLanguage = Locale.Language(identifier: app)
        let bookLanguage = book.map { Locale.Language(identifier: $0) }
        self.app = appLanguage.languageCode?.identifier ?? "und"
        self.book = bookLanguage.map { $0.languageCode?.identifier ?? "und" }
        let appGroup = Self.groupKey(for: appLanguage)
        let bookGroup = bookLanguage.map(Self.groupKey)
        var groups: [String] = []
        for group in [bookGroup, appGroup].compactMap({ $0 }) where group != "und" && !groups.contains(group) {
            groups.append(group)
            // Keep both Chinese sections together at the priority of the first Chinese language.
            switch group {
            case "zh-Hans": groups.append("zh-Hant")
            case "zh-Hant": groups.append("zh-Hans")
            default: break
            }
        }
        preferredGroups = groups
    }

    private static func groupKey(for language: Locale.Language) -> String {
        switch language.script ?? Locale.Language(identifier: language.maximalIdentifier).script {
        case .hanSimplified: return "zh-Hans"
        case .hanTraditional: return "zh-Hant"
        default: return language.languageCode?.identifier ?? "und"
        }
    }

    func rank(_ tag: String) -> Int {
        let key = Self.groupKey(for: Locale.Language(identifier: tag))
        return preferredGroups.firstIndex(of: key) ?? preferredGroups.count
    }

    func group(script: AppleChineseFont.Script?, languages: [String]) -> String {
        if let script { return script == .traditional ? "zh-Hant" : "zh-Hans" }
        let codes = Set(languages.compactMap { $0.split(whereSeparator: { $0 == "-" || $0 == "_" }).first?.lowercased() })
        // Japanese and Korean families commonly include a Latin alphabet too.
        for code in ["ja", "ko"] where codes.contains(code) { return code }
        // A Latin fallback alphabet should not hide a book's non-Latin fonts.
        if let book, codes.contains(book), Locale.Language(identifier: book).script?.identifier != "Latn" {
            return book
        }
        if codes.contains(app) { return app }
        if let book, codes.contains(book) { return book }
        if codes.contains("en") { return "en" }
        return codes.sorted().first ?? "und"
    }
}
