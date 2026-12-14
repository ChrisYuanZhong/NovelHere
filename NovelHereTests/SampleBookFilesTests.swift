import Foundation
import Testing
@testable import NovelHere

/// Decisions 116 and 122: which bundled books a fresh install adds for the app's language,
/// and in what order: the English sample book always, the language's own sample book unless
/// it is English, and one tutorial, last, so the library's usual orders show it first. (When
/// they are added is `SampleBooksTests` in the package; what they hold,
/// `BundledSampleBooksTests`.)
struct SampleBookFilesTests {
    private func names(_ language: String?) -> [String] {
        AppModel.sampleBookNames(appLanguage: language)
    }

    @Test func englishGetsTheEnglishSampleAndTutorial() {
        #expect(names("en") == ["AliceInWonderland", "NovelHereTutorial"])
        // No language, or one the app has no books in: as English.
        #expect(names(nil) == names("en"))
        #expect(names("fr") == names("en"))
    }

    @Test func anotherLanguageAddsItsOwnSampleAndTutorial() {
        #expect(names("zh-Hans") == ["AliceInWonderland", "JourneyToTheWest", "NovelHereTutorial-zh-Hans"])
    }

    /// Every language the app runs in gets its books from the bundle, with its own tutorial
    /// or the English one last.
    @Test func everyLocalizationGetsABundledTutorial() throws {
        let localizations = Bundle.main.localizations.filter { $0 != "Base" }
        #expect(Set(localizations).isSuperset(of: ["en", "zh-Hans"]))
        let englishTutorial = try #require(AppModel.sampleBookSets[AppModel.englishLocalization]?.tutorial)
        for localization in localizations {
            let names = names(localization)
            #expect(names.last == (AppModel.sampleBookSets[localization]?.tutorial ?? englishTutorial), "\(localization)")
            let files = AppModel.sampleBookFiles(named: names)
            #expect(files.map { $0.deletingPathExtension().lastPathComponent } == names, "\(localization)")
        }
    }

    @Test func everyBookIsBundledAsAnEPUB() throws {
        let names = Set(AppModel.sampleBookSets.values.flatMap { [$0.sample, $0.tutorial].compactMap(\.self) })
        #expect(names.isSuperset(of: ["AliceInWonderland", "JourneyToTheWest", "NovelHereTutorial", "NovelHereTutorial-zh-Hans"]))
        var identifiers = Set<String>()
        for name in names.sorted() {
            let file = try #require(Bundle.main.url(forResource: name, withExtension: "epub"), "\(name)")
            let data = try Data(contentsOf: file)
            #expect(data.starts(with: Data("PK".utf8)))
            // The EPUB generator stores all entries uncompressed.
            let identifier = try #require(AppModel.bundledBookIdentifiers.first {
                data.range(of: Data(">\($0)</dc:identifier>".utf8)) != nil
            })
            let insertion = identifiers.insert(identifier)
            #expect(insertion.inserted)
        }
    }
}
