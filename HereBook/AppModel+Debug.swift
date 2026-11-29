#if DEBUG
import Foundation
import Listening
import ListeningContracts
import ListeningCoordinator
import OSLog

/// Automation for simulator test runs, read from launch arguments (which land in
/// `UserDefaults`). Debug builds only: none of this exists in a Release build.
///
/// | Argument | Effect |
/// |---|---|
/// | `-HBResetData 1` | Deletes everything under Application Support (database, audio, books) and the first-run flag before the launch. Keychain items stay. |
/// | `-HBGrantConsent 1` | Gives the cloud consent after the launch. |
/// | `-HBImportConfig <absolute path>` | Imports every supported config with a key from that JSON file. Only the path is handled here; the facade's importer reads the file, and nothing of it is logged. |
/// | `-HBImportBook <absolute path>` | Imports that book file. |
/// | `-HBOpenFirstBook 1` | Opens the newest book in the reader. |
/// | `-HBPlay 1` | Starts playback once a book is open. |
/// | `-HBInitialTab library\|listen\|settings` | The tab shown first. |
/// | `-HBShowFirstRun 1` | Shows the first-run screen whatever the library holds. |
///
/// They run in this order after the launch: consent, config, book, reader, play.
enum DebugLaunch {
    private static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "DebugLaunch")
    /// The reset runs once per process, not again on a retried launch.
    private static var hasReset = false

    static func initialTab(_ defaults: UserDefaults) -> AppTab? {
        defaults.string(forKey: "HBInitialTab").flatMap(AppTab.init(rawValue:))
    }

    static func forcesFirstRun(_ defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: "HBShowFirstRun")
    }

    static func resetDataIfAsked(_ defaults: UserDefaults) {
        guard defaults.bool(forKey: "HBResetData"), !hasReset else { return }
        hasReset = true
        let files = FileManager.default
        if let support = try? files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false),
           let items = try? files.contentsOfDirectory(at: support, includingPropertiesForKeys: nil) {
            for item in items { try? files.removeItem(at: item) }
        }
        defaults.removeObject(forKey: AppModel.firstRunDismissedKey)
        logger.info("Application Support data deleted")
    }

    /// Every supported config with a key in the file, saved without asking.
    static func importConfigs(atPath path: String, into services: HereBookServices) async {
        do throws(ConfigImportFailure) {
            let preview = try services.previewConfigImport(fileAt: URL(fileURLWithPath: path))
            let ids = preview.candidates.filter { $0.unsupportedReason == nil && $0.hasKey }.map(\.id)
            let saved = try await services.commitConfigImport(preview, ids: Set(ids))
            logger.info("Configs imported: \(saved.count)")
        } catch {
            logger.error("Config import failed: \(error.message, privacy: .public)")
        }
    }
}

extension AppModel {
    func runDebugLaunch(_ services: HereBookServices) async {
        if defaults.bool(forKey: "HBGrantConsent") {
            try? await services.giveCloudConsent()
        }
        if let path = defaults.string(forKey: "HBImportConfig") {
            await DebugLaunch.importConfigs(atPath: path, into: services)
        }
        if let path = defaults.string(forKey: "HBImportBook") {
            await importBook(at: URL(fileURLWithPath: path))
        }
        if defaults.bool(forKey: "HBOpenFirstBook") {
            var books = services.books().makeAsyncIterator()
            if let newest = await books.next()?.first { await openReader(bookID: newest.id) }
        }
        if defaults.bool(forKey: "HBPlay"), services.coordinator.snapshot.book != nil {
            _ = try? await services.coordinator.play()
        }
    }
}
#endif
