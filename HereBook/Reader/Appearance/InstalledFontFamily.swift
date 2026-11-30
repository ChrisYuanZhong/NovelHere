import CoreText
import UIKit

/// A font family the system has (PLAN 4.5 "font family (system list, font picker ...)"), as
/// the font list offers it: by the name the reader asks for (`ReaderFont.family`), shown
/// under the family's own localised name (苹方-简 for PingFang SC in Chinese) in its own
/// regular face.
nonisolated struct InstalledFontFamily: Sendable, Hashable, Identifiable {
    /// `UIFont.familyName`: what `ReaderFont.family` holds.
    let name: String
    /// The family's name in the app's language, as the font gives it.
    let displayName: String
    /// The PostScript name of the face the family's name is shown in.
    let sampleFontName: String

    var id: String { name }

    /// The installed families that set Chinese text, by their shown names: those whose
    /// regular face lists a Chinese language among the ones CoreText says it supports.
    /// Families of imported fonts (registered for the process, so iOS lists them too) are
    /// left out; the list has them apart. Off the main actor: every family is opened.
    @concurrent
    static func chinese(excluding excluded: Set<String>) async -> [InstalledFontFamily] {
        UIFont.familyNames
            .filter { !excluded.contains($0) && !$0.hasPrefix(".") }
            .compactMap { name -> InstalledFontFamily? in
                guard let family = InstalledFontFamily(name: name), family.setsChinese else { return nil }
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
    }

    private var setsChinese: Bool {
        let font = CTFontCreateWithName(sampleFontName as CFString, 17, nil)
        let languages = CTFontCopySupportedLanguages(font) as? [String] ?? []
        return languages.contains { $0 == "zh" || $0.hasPrefix("zh-") }
    }
}
