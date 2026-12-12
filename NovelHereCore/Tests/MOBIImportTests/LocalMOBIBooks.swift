import Foundation

/// Where the owner's MOBI and AZW3 test books are on this machine. The books are
/// copyrighted and never part of the repository, and neither are their locations: the paths
/// come from the environment variable `NOVELHERE_TEST_MOBI_BOOKS` (paths separated by new
/// lines), else from the key "testMOBIBooks" of a paths file: the one the environment
/// variable `NOVELHERE_PATHS_FILE` names, else the gitignored `TestFixtures/paths.local.json`
/// at the repository root (see `paths.example.json` there). Paths that are not readable
/// are left out, and with none the tests that need the books are skipped.
enum LocalMOBIBooks {
    static let paths: [String] = {
        let environment = ProcessInfo.processInfo.environment
        var paths: [String] = []
        if let value = environment["NOVELHERE_TEST_MOBI_BOOKS"], !value.isEmpty {
            paths = value.split(whereSeparator: \.isNewline).map(String.init)
        } else {
            // <repository>/NovelHereCore/Tests/<target>/<this file>
            let repository = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
            let file = environment["NOVELHERE_PATHS_FILE"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
                ?? repository.appendingPathComponent("TestFixtures/paths.local.json")
            if let data = try? Data(contentsOf: file),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let values = object["testMOBIBooks"] as? [String] {
                paths = values
            }
        }
        return paths
            .map { NSString(string: $0).expandingTildeInPath }
            .filter { FileManager.default.isReadableFile(atPath: $0) }
    }()

    static var isAvailable: Bool { !paths.isEmpty }
}
