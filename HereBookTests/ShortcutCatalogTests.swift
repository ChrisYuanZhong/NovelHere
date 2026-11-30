import AppIntents
import Foundation
import Testing
@testable import HereBook

/// The App Intents catalog as the system reads it: the metadata Xcode extracts into the app
/// (`Metadata.appintents/extract.actionsdata`), so every action counts, including one added
/// later, and the App Shortcuts are checked in their real order (requests-4 decisions 21,
/// 22 and 24; PLAN 8).
struct ShortcutCatalogTests {
    private struct Catalog {
        var actions: [String: [String: Any]]
        var shortcuts: [[String: Any]]
    }

    private func catalog() throws -> Catalog {
        let url = try #require(
            Bundle.main.url(forResource: "extract", withExtension: "actionsdata", subdirectory: "Metadata.appintents"))
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return Catalog(
            actions: try #require(root["actions"] as? [String: [String: Any]]),
            shortcuts: try #require(root["autoShortcuts"] as? [[String: Any]]))
    }

    private func key(_ value: Any?) -> String? {
        (value as? [String: Any])?["key"] as? String
    }

    /// Every action's title starts with "Audiobook" (decision 22), the Shortcuts-app-only
    /// ones too.
    @Test func everyActionTitleStartsWithAudiobook() throws {
        let catalog = try catalog()
        #expect(catalog.actions.count >= 16)
        for (identifier, action) in catalog.actions {
            let title = try #require(key(action["title"]), "\(identifier) has no title")
            #expect(title.hasPrefix("Audiobook "), "\(identifier): \(title)")
        }
    }

    /// The same, from the types: the titles as the code declares them.
    @Test func everyIntentTypeTitleStartsWithAudiobook() {
        let intents: [any AppIntent.Type] = [
            ContinueListeningIntent.self, PlayBookIntent.self, PausePlaybackIntent.self, NavigateIntent.self,
            SetSleepTimerIntent.self, SetRateIntent.self, SetRateValueIntent.self, GetReadingStatusIntent.self,
            SwitchVoiceIntent.self, GetStatusIntent.self, GetCurrentSentenceIntent.self, GoToChapterIntent.self,
            OpenBookIntent.self, SeekIntent.self, StopPlaybackIntent.self, TogglePlayPauseIntent.self,
        ]
        for intent in intents {
            #expect(intent.title.key.hasPrefix("Audiobook "), "\(intent): \(intent.title.key)")
        }
    }

    /// At most 10 App Shortcuts (the system's limit), each with a short title starting with
    /// "Audiobook" and phrases that all name the app.
    @Test func appShortcutsFitTheLimitAndNameTheApp() throws {
        let shortcuts = try catalog().shortcuts
        #expect(!shortcuts.isEmpty)
        #expect(shortcuts.count <= 10)
        for shortcut in shortcuts {
            let identifier = shortcut["actionIdentifier"] as? String ?? "?"
            let shortTitle = key(shortcut["shortTitle"]) ?? ""
            #expect(shortTitle.hasPrefix("Audiobook "), "\(identifier): \(shortTitle)")
            let phrases = (shortcut["phraseTemplates"] as? [Any] ?? []).compactMap(key)
            #expect(!phrases.isEmpty, "\(identifier) has no phrases")
            for phrase in phrases {
                #expect(phrase.contains("${applicationName}"), "\(identifier): \(phrase)")
            }
        }
    }

    /// App Shortcut 1 is the parameterless "Audiobook Continue" (decision 21), and the rest
    /// follow the Siri Shortcuts page's order (decision 24).
    @Test func theOrderStartsWithTheParameterlessContinue() throws {
        let catalog = try catalog()
        let order = catalog.shortcuts.compactMap { $0["actionIdentifier"] as? String }
        #expect(order == [
            "ContinueListeningIntent", "PausePlaybackIntent", "NavigateIntent", "SetSleepTimerIntent",
            "SetRateIntent", "GetReadingStatusIntent", "SwitchVoiceIntent",
        ])
        let continueAction = try #require(catalog.actions["ContinueListeningIntent"])
        #expect((continueAction["parameters"] as? [Any])?.isEmpty == true)
        #expect(key(continueAction["title"]) == "Audiobook Continue")
        let phrases = (catalog.shortcuts.first?["phraseTemplates"] as? [Any] ?? []).compactMap(key)
        #expect(phrases.contains("${applicationName} continue"))
    }

    /// "Audiobook sleep timer" works with no length (decision 23): the timer is optional and
    /// a phrase without it is registered next to the phrases with one.
    @Test func theSleepTimerHasAPhraseWithNoLength() throws {
        let catalog = try catalog()
        let action = try #require(catalog.actions["SetSleepTimerIntent"])
        let timer = try #require((action["parameters"] as? [[String: Any]])?.first { $0["name"] as? String == "timer" })
        #expect(timer["isOptional"] as? Bool == true)
        let shortcut = try #require(catalog.shortcuts.first { $0["actionIdentifier"] as? String == "SetSleepTimerIntent" })
        let phrases = (shortcut["phraseTemplates"] as? [Any] ?? []).compactMap(key)
        #expect(phrases.contains("${applicationName} sleep timer"))
        #expect(phrases.contains("${applicationName} sleep timer ${timer}"))
    }

    /// "Audiobook Play Book" stays a Shortcuts-app action with its book and start, not an
    /// App Shortcut.
    @Test func playBookIsAShortcutsAppActionOnly() throws {
        let catalog = try catalog()
        let action = try #require(catalog.actions["PlayBookIntent"])
        let names = (action["parameters"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        #expect(Set(names) == ["book", "start"])
        #expect(!catalog.shortcuts.contains { $0["actionIdentifier"] as? String == "PlayBookIntent" })
    }
}
