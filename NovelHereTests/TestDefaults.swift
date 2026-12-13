import Foundation

/// A defaults domain of one test's own.
///
/// `removePersistentDomain` empties a domain, but the preferences daemon writes the file
/// again, empty, and a run with a new name for each test left a few hundred files in the
/// test host's `Library/Preferences`, more at every run. The daemon writes when it likes,
/// so a file removed straight after the test can come back; what is sure is that nothing
/// holds a domain of an earlier run. So the first domain made in a run removes the files
/// earlier runs left, and the count stays at one run's.
enum TestDefaults {
    private static let marker = ".NovelHereTestDefaults."

    /// A new, empty domain named after its owner; `name` is what `remove` takes.
    static func make(_ owner: String) -> (defaults: UserDefaults, name: String) {
        _ = sweptEarlierRuns
        let name = owner + marker + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return (defaults, name)
    }

    /// Empties the domain and removes its file, if the daemon has written one by now.
    static func remove(_ made: (defaults: UserDefaults, name: String)) {
        made.defaults.removePersistentDomain(forName: made.name)
        made.defaults.synchronize()
        if let folder { try? FileManager.default.removeItem(at: folder.appending(path: made.name + ".plist")) }
    }

    private static var folder: URL? {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?.appending(path: "Preferences")
    }

    /// The names tests gave their domains before this type: a prefix and a UUID.
    private static let earlierPrefixes = [
        "DownloadSheetValueTests.", "SleepTimerLengthTests-", "LibrarySortTests.", "PlayerPullTests.dimming.",
    ]

    private static let sweptEarlierRuns: Void = {
        guard let folder, let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        // Not only `.plist`: the daemon's half-written copies have a suffix after it.
        for name in names where name.contains(".plist") {
            let isOurs = name.contains(marker) || earlierPrefixes.contains { name.hasPrefix($0) }
            if isOurs { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
        }
    }()
}
