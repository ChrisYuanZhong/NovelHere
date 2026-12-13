import AppIntents
import Foundation
import Testing
@testable import NovelHere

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
        // "Audiobook timer off", "Audiobook 30 minutes" (requests-9).
        #expect(phrases.contains("${applicationName} ${timer}"))
    }

    // MARK: - The phrase index (requests-9)

    /// What Siri matches against: the build's `Metadata.appintents/root.ssu.yaml`, read as
    /// far as these tests need it (the option values per parameter and language, and the
    /// phrase templates per language).
    private struct PhraseIndex {
        /// Parameter name → locale → values ("NavigateOption" → "en" → ["Go Back", …]).
        var values: [String: [String: [String]]] = [:]
        /// Locale → every phrase template, without the optional "{${+prefix} }".
        var utterances: [String: [String]] = [:]
    }

    /// The index as YAML; nil when this build has none. An incremental build of Xcode 27.1
    /// can extract `Metadata.appintents` again without training the phrases again, which
    /// leaves the folder without `root.ssu.yaml` while the compiled index
    /// (`compiledPhrases(_:)`) stays; a clean build always writes it.
    private func phraseIndex() throws -> PhraseIndex? {
        guard let url = Bundle.main.url(forResource: "root.ssu", withExtension: "yaml", subdirectory: "Metadata.appintents")
        else { return nil }
        var index = PhraseIndex()
        var variable: String?
        var isParameter = false
        var locale = ""
        func unquoted(_ text: Substring) -> String {
            text.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        }
        for line in try String(contentsOf: url, encoding: .utf8).components(separatedBy: .newlines) {
            if line.hasPrefix("- name: ") {
                variable = String(line.dropFirst("- name: ".count))
                isParameter = false
            } else if line.contains("type: ssu/parameter") {
                isParameter = true
            } else if let range = line.range(of: "- locale: ") {
                locale = String(line[range.upperBound...])
            } else if let variable, isParameter, line.hasPrefix("    - ") {
                index.values[variable, default: [:]][locale, default: []].append(unquoted(line.dropFirst(6)))
            } else if variable == nil, line.hasPrefix("          - ") {
                let phrase = unquoted(line.dropFirst(12)).replacingOccurrences(of: "{${+prefix} }", with: "")
                index.utterances[locale, default: []].append(phrase)
            }
        }
        return index
    }

    /// The compiled index of one language (`<language>.lproj/nlu.appintents/nlu.lzfse`),
    /// decompressed: binary, with every phrase Siri stores in UTF-8 ("Audiobook Last
    /// Paragraph", "听书上一段").
    private func compiledPhrases(_ language: String) throws -> Data {
        let url = try #require(
            Bundle.main.url(forResource: "nlu", withExtension: "lzfse", subdirectory: "nlu.appintents", localization: language))
        return try (Data(contentsOf: url) as NSData).decompressed(using: .lzfse) as Data
    }

    /// The app's own words in Chinese, as the zh-Hans build has them.
    private func chinese(_ key: String) throws -> String {
        let path = try #require(Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        return bundle.localizedString(forKey: key, value: nil, table: nil)
    }

    private static let appNames = ["Audiobook", "NovelHere", "听书", "书在"]

    /// Whether the compiled index stores `phrase` as a phrase of its own, not only inside a
    /// longer one ("听书后退" inside "让听书后退"). The decompressed nlu.lzfse (an undocumented
    /// layout, read on Xcode 27.1) stores each phrase as its UTF-8 length (UInt32, little
    /// endian), its bytes and a NUL.
    static func storedPhrase(_ phrase: String, in index: Data) -> Bool {
        let bytes = Data(phrase.utf8)
        var needle = Data()
        withUnsafeBytes(of: UInt32(bytes.count).littleEndian) { needle.append(contentsOf: $0) }
        needle.append(bytes)
        needle.append(0)
        return index.range(of: needle) != nil
    }

    /// Siri hears an option by its title alone: the build expands "${applicationName} ${move}"
    /// with each case's title, never its synonyms (Metadata.appintents/root.ssu.yaml), so no
    /// option value may begin with an app name in either language (requests-9: "Audiobook
    /// Last Paragraph" was indexed as "Audiobook Audiobook Last Paragraph").
    @Test func optionTitlesAreTheWordsSaidAfterTheAppName() throws {
        guard let index = try phraseIndex() else {
            // The compiled index: no app name followed by another, and the owner's phrase.
            let english = try compiledPhrases("en")
            let chineseIndex = try compiledPhrases("zh-Hans")
            #expect(Self.storedPhrase("Audiobook Last Paragraph", in: english))
            #expect(Self.storedPhrase("听书上一段", in: chineseIndex))
            for first in Self.appNames {
                for second in Self.appNames {
                    for doubled in ["\(first) \(second)", first + second] {
                        #expect(english.range(of: Data(doubled.utf8)) == nil, "\(doubled)")
                        #expect(chineseIndex.range(of: Data(doubled.utf8)) == nil, "\(doubled)")
                    }
                }
            }
            return
        }
        let values = index.values.values.flatMap { $0.values.flatMap { $0 } }
        #expect(values.count >= 2 * (11 + 5 + 9 + 4))
        #expect(values.contains("Last Paragraph"))
        #expect(values.contains("上一段"))
        for value in values {
            for name in Self.appNames {
                #expect(!value.hasPrefix(name), "\(value)")
            }
        }
    }

    /// Every Audiobook Move sub-item on the Siri Shortcuts page says "Audiobook" (听书) and the
    /// option's title, and that is a phrase of the index in both languages: the title is a
    /// value of the option, and "${applicationName} ${move}" (zh "${applicationName}${move}",
    /// no space) is a template.
    @Test func everyMovePhraseOnTheSiriPageIsIndexed() throws {
        #expect(try chinese("“Hey Siri, Audiobook %@”") == "“嘿 Siri，听书%@”")
        let titles = try NavigateOption.allCases.map { option in
            let title = try #require(NavigateOption.caseDisplayRepresentations[option]).title.key
            return (option, english: title, chinese: try chinese(title))
        }
        #expect(titles.map(\.chinese).contains("跳回"))
        #expect(titles.map(\.chinese).contains("跳过"))
        guard let index = try phraseIndex() else {
            let english = try compiledPhrases("en")
            let chineseIndex = try compiledPhrases("zh-Hans")
            for (option, title, chineseTitle) in titles {
                #expect(Self.storedPhrase("Audiobook \(title)", in: english), "\(option)")
                #expect(Self.storedPhrase("听书\(chineseTitle)", in: chineseIndex), "\(option)")
            }
            return
        }
        let english = try #require(index.values["NavigateOption"]?["en"])
        let chineseValues = try #require(index.values["NavigateOption"]?["zh-Hans"])
        #expect(index.utterances["en"]?.contains("${+applicationName} ${NavigateOption}") == true)
        #expect(index.utterances["zh-Hans"]?.contains("${+applicationName}${NavigateOption}") == true)
        for (option, title, chineseTitle) in titles {
            #expect(english.contains(title), "\(option)")
            #expect(chineseValues.contains(chineseTitle), "\(option)")
        }
    }

    /// Siri hears the app's name in each language (decision 125): the build trains each
    /// language's phrases with its display name from InfoPlist.strings (书在 in Chinese,
    /// NovelHere in English) and the alternative names as Info.plist lists them, untranslated
    /// (Audiobook, 听书, NovelHere). So "书在继续" is a Chinese phrase and English has no 书在;
    /// NovelHere stays a Chinese name through the third alternative name, for Siri set to
    /// Mandarin on a phone whose Home Screen says NovelHere.
    @Test func eachLanguageTrainsItsOwnAppName() throws {
        let english = try compiledPhrases("en")
        let chineseIndex = try compiledPhrases("zh-Hans")
        for phrase in ["书在继续", "继续书在", "书在接着听", "书在播放", "听书继续", "NovelHere继续"] {
            #expect(Self.storedPhrase(phrase, in: chineseIndex), "\(phrase)")
        }
        #expect(Self.storedPhrase("NovelHere continue", in: english))
        #expect(Self.storedPhrase("Audiobook continue", in: english))
        #expect(english.range(of: Data("书在".utf8)) == nil)
        let names = try #require(Bundle.main.object(forInfoDictionaryKey: "INAlternativeAppNames") as? [[String: String]])
        // Apple's limit is three per localization.
        #expect(names.map { $0["INAlternativeAppName"] } == ["Audiobook", "听书", "NovelHere"])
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
