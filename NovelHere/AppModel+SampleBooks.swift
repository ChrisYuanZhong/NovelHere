import Foundation
import OSLog

// The books of a fresh install (decisions 116 and 122), bundled from `NovelHere/SampleBooks`
// (built by `scripts/samples/make_sample_books.py`): the public-domain excerpts from
// Alice’s Adventures in Wonderland and 西游记, and the tutorial in English
// and in Simplified Chinese.
extension AppModel {
    /// Stable OPF identifiers from make_sample_books.py, including copies imported
    /// by earlier versions. A personal book with the same title stays personal.
    static let bundledBookIdentifiers: Set<String> = [
        "urn:uuid:9f31773a-0698-46f6-a8f1-0da4bf51c436",
        "urn:uuid:b615983b-73d4-4877-b897-9d589f63d787",
        "urn:uuid:3b0f6f1e-5c4a-4f43-9a52-8d3e6a0c7b11",
        "urn:uuid:9c1d2e74-0b6a-4e85-8f3d-51a7c2e4d690",
        "urn:uuid:1795c159-2489-4343-a8ba-2fa85c63edb7",
        "urn:uuid:cd5b4416-7a63-449c-b3bb-33559914e570",
    ]

    /// A localization's own bundled books (each a file's name, without the extension).
    struct SampleBookSet: Sendable {
        /// A short public-domain book in its language, if it has one.
        var sample: String?
        /// The tutorial in its language, if it has one.
        var tutorial: String?
    }

    /// The localization every install gets the sample book of, and whose tutorial stands in
    /// for a localization that has none.
    static let englishLocalization = "en"

    /// The bundled books by the app's localization, as `Bundle.preferredLocalizations` names
    /// it ("en", "zh-Hans"; not the books' `dc:language`, "zh-CN").
    static let sampleBookSets: [String: SampleBookSet] = [
        englishLocalization: SampleBookSet(sample: "AliceInWonderland", tutorial: "NovelHereTutorial"),
        "zh-Hans": SampleBookSet(sample: "JourneyToTheWest", tutorial: "NovelHereTutorial-zh-Hans"),
    ]

    /// The books a fresh install adds for the app's localization (nil, or one with no books
    /// of its own, is English), in import order: the English sample book, always; the
    /// localization's own sample book, if it has one; then one tutorial, the localization's
    /// or else the English one. The tutorial is imported last, so it is the newest and the
    /// library's usual orders (Recently Read, Recently Added) show it first.
    static func sampleBookNames(appLanguage: String?) -> [String] {
        let english = sampleBookSets[englishLocalization]
        let own = appLanguage.flatMap { sampleBookSets[$0] }
        var names = [english?.sample]
        if appLanguage != englishLocalization { names.append(own?.sample) }
        names.append(own?.tutorial ?? english?.tutorial)
        return names.compactMap(\.self)
    }

    /// The bundled files of `names`, in their order; a name missing from `bundle` is left out.
    static func sampleBookFiles(named names: [String], bundle: Bundle = .main) -> [URL] {
        names.compactMap { bundle.url(forResource: $0, withExtension: "epub") }
    }

    /// Imports the app language's books through the library's importer, as any book: its
    /// progress row shows, and a failure is in its alert. Called after a launch whose
    /// `claimSampleBooks()` said yes (`onboardingState.addsSampleBooks`); the language is the
    /// one the app shows then, and a later change of it adds nothing.
    func importSampleBooks() async {
        let names = Self.sampleBookNames(appLanguage: Bundle.main.preferredLocalizations.first)
        let files = Self.sampleBookFiles(named: names)
        if files.count < names.count {
            let found = Set(files.map { $0.deletingPathExtension().lastPathComponent })
            let missing = names.filter { !found.contains($0) }.joined(separator: ", ")
            Logger(subsystem: "com.chriszhong.NovelHere", category: "Launch")
                .error("Sample books missing from the bundle: \(missing, privacy: .public)")
        }
        await bookImporter.importFiles(files, into: self)
    }
}
