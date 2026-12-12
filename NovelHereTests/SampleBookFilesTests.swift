import Foundation
import Testing
@testable import NovelHere

/// Decision 116: both sample books are in the app's bundle, and the one in the app's
/// language is imported last, so the library's usual orders show it first. (When they are
/// added is `SampleBooksTests` in the package; what they hold, `BundledSampleBooksTests`.)
struct SampleBookFilesTests {
    private func names(_ language: String?) -> [String] {
        AppModel.sampleBookFiles(appLanguage: language).map { $0.deletingPathExtension().lastPathComponent }
    }

    @Test func bothAreBundledAndTheAppsLanguageComesLast() throws {
        #expect(names("en") == ["ZhuZiqingEssays", "AesopsFables"])
        #expect(names("zh-Hans") == ["AesopsFables", "ZhuZiqingEssays"])
        #expect(names("zh-Hant") == ["AesopsFables", "ZhuZiqingEssays"])
        // No language, or another one: English last.
        #expect(names(nil) == names("en"))
        #expect(names("fr") == names("en"))
        for file in AppModel.sampleBookFiles(appLanguage: "en") {
            #expect(try Data(contentsOf: file).starts(with: Data("PK".utf8)), "\(file.lastPathComponent)")
        }
    }
}
