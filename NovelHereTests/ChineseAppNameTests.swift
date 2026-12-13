import Foundation
import Testing

/// Decision 125: in Chinese the app is 书在 (the owner: "the app name on the home screen when
/// system language is chinese should show as 书在"). The zh-Hans build names it so on the Home
/// Screen, in Settings, in notifications and to Siri and VoiceOver, English keeps NovelHere,
/// and no Chinese string of the app says NovelHere except the Siri page's footer (`allowed`).
@MainActor struct ChineseAppNameTests {
    /// The built app's InfoPlist.strings in `language`.
    private static func infoPlistStrings(_ language: String) throws -> [String: String] {
        let url = try #require(
            Bundle.main.url(forResource: "InfoPlist", withExtension: "strings", subdirectory: nil, localization: language))
        let data = try Data(contentsOf: url)
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
    }

    @Test func theChineseNameIsShuZai() throws {
        let chinese = try Self.infoPlistStrings("zh-Hans")
        #expect(chinese["CFBundleDisplayName"] == "书在")
        #expect(chinese["CFBundleName"] == "书在")
        #expect(chinese["CFBundleSpokenName"] == "书在")
        let english = try Self.infoPlistStrings("en")
        #expect(english["CFBundleDisplayName"] == "NovelHere")
        #expect(english["CFBundleName"] == "NovelHere")
        #expect(english["CFBundleSpokenName"] == "Novel Here")
    }

    /// zh-Hans values that may still say NovelHere, by key: a Chinese string that names the
    /// English name on purpose, or holds a URL or an identifier with it in. Only the Siri
    /// Shortcuts page's footer does: it lists the names a Chinese phrase may start with, and
    /// NovelHere is one (the third `INAlternativeAppNames` entry). Every other Chinese mention
    /// of the app is “书在”; the support mail's subject ("NovelHere Support, version …") and
    /// the diagnostics file's name are not in the catalogs.
    static let allowed: Set<String> = [
        "These work as soon as NovelHere is installed: say “Hey Siri” (or “Siri”) and the phrase. Each phrase must "
            + "include Audiobook, NovelHere or 听书, which is Apple's rule for app shortcuts. To use other words, make "
            + "your own shortcut in the Shortcuts app.",
    ]

    /// No zh-Hans value of the three catalogs, variations included, names NovelHere (in any
    /// case, with or without the space Siri's spoken name has) outside `allowed`; and a key
    /// that names it in English has a zh-Hans value, since without one the Chinese UI would
    /// show the English.
    @Test func noChineseTextNamesNovelHere() throws {
        func namesNovelHere(_ text: String) -> Bool {
            text.lowercased().replacingOccurrences(of: " ", with: "").contains("novelhere")
        }
        var checked = 0
        for name in ["Localizable.xcstrings", "InfoPlist.xcstrings", "AppShortcuts.xcstrings"] {
            for (key, value) in try OpenAICompatibleGuideTests.catalog(name) {
                let entry = try #require(value as? [String: Any], "\(key)")
                let localizations = entry["localizations"] as? [String: Any]
                let english = localizations?["en"].map(OpenAICompatibleGuideTests.values(in:)) ?? []
                guard let chinese = localizations?["zh-Hans"] else {
                    if ([key] + english).contains(where: namesNovelHere) {
                        Issue.record("\(name): “\(key)” names NovelHere and has no zh-Hans")
                    }
                    continue
                }
                let values = OpenAICompatibleGuideTests.values(in: chinese)
                checked += values.count
                if values.contains(where: namesNovelHere), !Self.allowed.contains(key) {
                    Issue.record("\(name): the zh-Hans of “\(key)” names NovelHere")
                }
            }
        }
        #expect(checked > 1000)
        // The app's own words in Chinese, as the zh-Hans build has them.
        let path = try #require(Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        #expect(bundle.localizedString(forKey: "Welcome to NovelHere", value: nil, table: nil) == "欢迎使用“书在”")
        for key in Self.allowed {
            #expect(bundle.localizedString(forKey: key, value: nil, table: nil).contains("“书在”"), "\(key)")
        }
    }
}
