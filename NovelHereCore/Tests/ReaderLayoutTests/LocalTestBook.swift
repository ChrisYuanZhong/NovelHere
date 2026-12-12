import Foundation

/// Where the owner's test EPUB is on this machine. The book is copyrighted and is never
/// part of the repository, and neither is its location: the path comes from the environment
/// variable `NOVELHERE_TEST_EPUB`, or else from the key "testEPUB" of a paths file: the one
/// the environment variable `NOVELHERE_PATHS_FILE` names, else the gitignored
/// `TestFixtures/paths.local.json` at the repository root (see `paths.example.json` there).
/// With neither, or when the file is not readable, the tests that need the book are skipped.
enum LocalTestBook {
    static let path: String? = {
        let environment = ProcessInfo.processInfo.environment
        if let value = environment["NOVELHERE_TEST_EPUB"], !value.isEmpty {
            return NSString(string: value).expandingTildeInPath
        }
        // <repository>/NovelHereCore/Tests/<target>/<this file>
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let file = environment["NOVELHERE_PATHS_FILE"].flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath)
        } ?? repository.appendingPathComponent("TestFixtures/paths.local.json")
        guard let data = try? Data(contentsOf: file),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = object["testEPUB"] as? String, !value.isEmpty
        else { return nil }
        return NSString(string: value).expandingTildeInPath
    }()

    static var isAvailable: Bool {
        path.map { FileManager.default.isReadableFile(atPath: $0) } ?? false
    }

    /// The book's location. Only called from tests that are enabled by `isAvailable`.
    static var url: URL { URL(fileURLWithPath: path ?? "") }
}
