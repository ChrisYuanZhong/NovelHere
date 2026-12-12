import Foundation
import OSLog

// The sample books of a fresh install (decision 116): Aesop's Fables (Townsend's 1867
// translation) and two essays of 朱自清, public domain, bundled from `NovelHere/SampleBooks`
// (built by `scripts/samples/make_sample_books.py`).
extension AppModel {
    /// The bundled books' names, without the extension.
    static let sampleBookNames = (english: "AesopsFables", chinese: "ZhuZiqingEssays")

    /// The sample books in import order: the one in the app's language last, so it is the
    /// newest and the library's usual orders (Recently Read, Recently Added) show it first.
    /// A file missing from `bundle` is left out.
    static func sampleBookFiles(appLanguage: String?, bundle: Bundle = .main) -> [URL] {
        let chineseFirst = appLanguage?.lowercased().hasPrefix("zh") == true
        let names = chineseFirst
            ? [sampleBookNames.english, sampleBookNames.chinese]
            : [sampleBookNames.chinese, sampleBookNames.english]
        return names.compactMap { bundle.url(forResource: $0, withExtension: "epub") }
    }

    /// Imports the sample books through the library's importer, as any book: its progress
    /// row shows, and a failure is in its alert. Called after a launch whose
    /// `claimSampleBooks()` said yes (`onboardingState.addsSampleBooks`).
    func importSampleBooks() async {
        let files = Self.sampleBookFiles(appLanguage: Bundle.main.preferredLocalizations.first)
        if files.count < 2 {
            Logger(subsystem: "com.chriszhong.NovelHere", category: "Launch")
                .error("Sample books missing from the bundle: \(2 - files.count, privacy: .public)")
        }
        await bookImporter.importFiles(files, into: self)
    }
}
