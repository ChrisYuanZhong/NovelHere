import Foundation
import Listening
import Testing
@testable import NovelHere

/// What's an OpenAI-Compatible Server? (decision 124): the guide reads in English and in
/// Chinese, every string of it has its Chinese, the Chinese leaves out what is English only
/// and names OpenAI once, each failure it quotes is the start of the app's own message, and
/// no other Chinese text of the app names OpenAI.
@MainActor struct OpenAICompatibleGuideTests {
    static let english = Locale(identifier: "en_US")
    static let chinese = Locale(identifier: "zh-Hans")
    /// The blocks that are English only, verbatim data and never keys of the catalog.
    static let englishOnly: Set<String> = ["intro.openai", "link.openrouter"]

    /// Every text of the guide in `locale`, with the id of the block it is in: headers,
    /// paragraphs, link titles and notes, the quoted messages and their fixes, the footer.
    static func texts(_ locale: Locale) -> [(id: String, text: String)] {
        var texts: [(id: String, text: String)] = []
        for section in OpenAICompatibleGuide.sections(locale: locale) {
            if let header = section.header { texts.append((section.id, header)) }
            for block in section.blocks {
                switch block.content {
                case .paragraph(let text):
                    texts.append((block.id, text))
                case .link(let title, let note, _):
                    texts.append((block.id + ".title", title))
                    texts.append((block.id, note))
                case .trouble(let message, let fix):
                    texts.append((block.id + ".message", message))
                    texts.append((block.id, fix))
                }
            }
        }
        texts.append(("footer", OpenAICompatibleGuide.string(OpenAICompatibleGuide.footer, locale)))
        return texts
    }

    static func block(_ id: String, _ locale: Locale) -> OpenAICompatibleGuide.Block.Content? {
        OpenAICompatibleGuide.sections(locale: locale).flatMap(\.blocks).first { $0.id == id }?.content
    }

    static func paragraph(_ id: String, _ locale: Locale) -> String? {
        if case .paragraph(let text) = block(id, locale) { text } else { nil }
    }

    /// A source file of the app, next to the tests.
    static func repositoryFile(_ path: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(path)
    }

    static func catalog(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: repositoryFile("NovelHere/\(name)"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(catalog["strings"] as? [String: Any])
    }

    /// Every string value under a localization: its string unit, its variations' and its
    /// substitutions'.
    static func values(in node: Any) -> [String] {
        if let dictionary = node as? [String: Any] {
            return dictionary.flatMap { key, value in
                key == "value" ? [value as? String].compactMap { $0 } : values(in: value)
            }
        }
        return (node as? [Any])?.flatMap(values(in:)) ?? []
    }

    // MARK: - The guide

    @Test func bothLanguagesHaveTheSameSectionsAndBlocks() {
        let english = OpenAICompatibleGuide.sections(locale: Self.english)
        let chinese = OpenAICompatibleGuide.sections(locale: Self.chinese)
        #expect(english.map(\.id) == ["intro", "choose", "add", "network", "voices", "costs", "privacy", "trouble"])
        #expect(chinese.map(\.id) == english.map(\.id))
        #expect(english.first?.header == nil)
        #expect(chinese.first?.header == nil)
        #expect(english.dropFirst().allSatisfy { $0.header?.isEmpty == false })
        #expect(chinese.dropFirst().allSatisfy { $0.header?.isEmpty == false })

        // The Chinese is the English without its English-only blocks.
        let englishBlocks = english.flatMap { $0.blocks.map(\.id) }
        let chineseBlocks = chinese.flatMap { $0.blocks.map(\.id) }
        #expect(Self.englishOnly.isSubset(of: englishBlocks))
        #expect(chineseBlocks == englishBlocks.filter { !Self.englishOnly.contains($0) })
        #expect(Set(englishBlocks).count == englishBlocks.count)

        for locale in [Self.english, Self.chinese] {
            #expect(Self.texts(locale).allSatisfy { !$0.text.isEmpty })
            #expect(!OpenAICompatibleGuide.string(OpenAICompatibleGuide.rowTitle, locale).isEmpty)
            #expect(!OpenAICompatibleGuide.string(OpenAICompatibleGuide.title, locale).isEmpty)
        }
    }

    /// No Chinese text is its English one, except the link titles that are only a name.
    @Test func everyTextIsTranslated() throws {
        let english = Dictionary(uniqueKeysWithValues: Self.texts(Self.english).map { ($0.id, $0.text) })
        let names: Set<String> = ["link.kokoro.title", "link.localai.title", "link.chatterbox.title"]
        for (id, chinese) in Self.texts(Self.chinese) {
            let original = try #require(english[id], "\(id)")
            if names.contains(id) {
                #expect(chinese == original, "\(id)")
            } else {
                #expect(chinese != original, "\(id)")
            }
        }
        for resource in [OpenAICompatibleGuide.rowTitle, OpenAICompatibleGuide.title] {
            #expect(OpenAICompatibleGuide.string(resource, Self.chinese) != OpenAICompatibleGuide.string(resource, Self.english))
        }
        #expect(OpenAICompatibleGuide.string(OpenAICompatibleGuide.rowTitle, Self.chinese) == "什么是自定义语音服务器？")
        #expect(OpenAICompatibleGuide.string(OpenAICompatibleGuide.title, Self.chinese) == "服务器指南")
    }

    /// The guide's 41 keys are in the catalog with their zh-Hans, under "Server guide:".
    @Test func everyKeyIsInTheCatalogWithItsChinese() throws {
        let keys = OpenAICompatibleGuide.catalogResources.map(\.key)
        #expect(keys.count == 41)
        #expect(Set(keys).count == keys.count)
        let path = try #require(Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        let catalog = try Self.catalog("Localizable.xcstrings")
        for key in keys {
            let chinese = bundle.localizedString(forKey: key, value: "\u{0}", table: nil)
            #expect(chinese != "\u{0}", "\(key)")
            #expect(chinese != key, "\(key)")
            let entry = try #require(catalog[key] as? [String: Any], "\(key)")
            #expect((entry["comment"] as? String)?.hasPrefix("Server guide: ") == true, "\(key)")
        }
        // Only the guide's keys carry the prefix the Chinese scan allows.
        let prefixed = catalog.compactMap { key, value -> String? in
            let comment = (value as? [String: Any])?["comment"] as? String
            return comment?.hasPrefix("Server guide:") == true ? key : nil
        }
        #expect(Set(prefixed) == Set(keys))
    }

    @Test func theIntroSaysWhatTheServerIs() throws {
        let english = try #require(Self.paragraph("intro.what", Self.english))
        #expect(english.contains("OpenAI's speech API"))
        let chinese = try #require(Self.paragraph("intro.what", Self.chinese))
        for phrase in ["自定义语音服务器", "兼容 OpenAI 语音接口", "标准语音接口"] {
            #expect(chinese.contains(phrase), "\(phrase)")
        }
        // English only: OpenAI's own service, with its shutdown date, worded
        // so it stays true after that date.
        let openAI = try #require(Self.paragraph("intro.openai", Self.english))
        #expect(openAI.contains("only until January 6, 2027"))
        #expect(!openAI.contains(" is one"))
        #expect(Self.block("intro.openai", Self.chinese) == nil)
        #expect(Self.block("link.openrouter", Self.chinese) == nil)
    }

    /// The only Chinese text of the app that names OpenAI does it once.
    @Test func theChineseGuideNamesOpenAIOnce() {
        let chinese = Self.texts(Self.chinese).map(\.text).joined(separator: "\n").lowercased()
        #expect(chinese.components(separatedBy: "openai").count - 1 == 1)
        for resource in [OpenAICompatibleGuide.rowTitle, OpenAICompatibleGuide.title] {
            #expect(!OpenAICompatibleGuide.string(resource, Self.chinese).lowercased().contains("openai"))
        }
    }

    @Test func everyLinkIsHTTPS() {
        let links = OpenAICompatibleGuide.sections(locale: Self.english).flatMap(\.blocks).compactMap { block in
            if case .link(_, _, let url) = block.content { url } else { nil }
        }
        #expect(links.count == 5)
        #expect(links.allSatisfy { $0.scheme == "https" && $0.host() != nil })
    }

    // MARK: - The app's own messages

    /// The language the app runs in here, as `OpenAICompatibleText.message` words it.
    static var runningLanguage: String { Bundle.main.preferredLocalizations.first ?? "en" }

    /// The catalog's text for `key` in `language`: in English, the source language, the key
    /// itself unless the catalog words it otherwise.
    static func catalogText(_ key: String, _ language: String) throws -> String {
        guard let path = Bundle.main.path(forResource: language, ofType: "lproj") else {
            #expect(language == "en", "no \(language).lproj")
            return key
        }
        let bundle = try #require(Bundle(path: path))
        let text = bundle.localizedString(forKey: key, value: language == "en" ? nil : "\u{0}", table: nil)
        #expect(text != "\u{0}", "\(key) (\(language))")
        return text
    }

    /// A quoted message without its quotes and the "…" that says it goes on. In Chinese a quote
    /// inside the quote is ‘ ’ (“服务器的回答不是‘书在’能播放的 MP3 音频。”, decision 125), so it
    /// is given back the message's own “ ”.
    static func unquoted(_ quote: String, language: String = "en") -> String {
        var text = quote
        if text.hasPrefix("“") { text.removeFirst() }
        if text.hasSuffix("”") { text.removeLast() }
        if text.hasSuffix("…") { text.removeLast() }
        if language.hasPrefix("zh") {
            text = text.replacingOccurrences(of: "‘", with: "“").replacingOccurrences(of: "’", with: "”")
        }
        return text
    }

    /// Each troubleshooting line, the failures whose message it quotes, and that message's key.
    static let quoted: [(id: String, failure: CloudCallFailure, key: String, arguments: [any CVarArg])] = [
        ("trouble.reach", .cannotReach, "Couldn't reach the server. Check the address and your connection.", []),
        (
            "trouble.notCompatible", .notOpenAICompatible,
            "This address answered, but not as an OpenAI-compatible server. Check the address; it usually ends in /v1.", []
        ),
        ("trouble.secure", .blockedNetwork, "Couldn't connect to the server securely, or this network needs you to sign in.", []),
        (
            "trouble.refused", .serverRefused(status: 404, message: "Unknown voice"), "The server refused the request (%lld): %@",
            [404, "Unknown voice"]
        ),
        (
            "trouble.refused", .serverRefused(status: 404, message: nil),
            "The server refused the request (%lld). Check the model and the voice.", [404]
        ),
        ("trouble.badAudio", .badAudio, "The server's answer isn't MP3 audio NovelHere can play.", []),
    ]

    /// The keys are the app's: `OpenAICompatibleText.message` says what the catalog says.
    @Test func theQuotedKeysAreTheAppsMessages() throws {
        let language = Self.runningLanguage
        for (id, failure, key, arguments) in Self.quoted {
            let format = try Self.catalogText(key, language)
            let expected = arguments.isEmpty ? format : String(format: format, arguments: arguments)
            #expect(OpenAICompatibleText.message(failure) == expected, "\(id)")
        }
        #expect(try OpenAICompatibleText.message(.offline) == Self.catalogText("No internet connection.", language))
    }

    /// Each quoted message is the start of the app's own message, in both languages.
    @Test(arguments: ["en", "zh-Hans"])
    func eachQuotedMessageStartsTheAppsMessage(language: String) throws {
        let locale = Locale(identifier: language)
        for (id, _, key, _) in Self.quoted {
            guard case .trouble(let message, _) = Self.block(id, locale) else {
                Issue.record("\(id) is not a troubleshooting line")
                continue
            }
            #expect(message.hasPrefix("“") && message.hasSuffix("”"), "\(id)")
            let quote = Self.unquoted(message, language: language)
            #expect(quote.count > 5, "\(id)")
            #expect(try Self.catalogText(key, language).hasPrefix(quote), "\(id) (\(language)): \(quote)")
        }
        // The local network paragraph quotes "No internet connection." without its period (in
        // Chinese after the app's quoted name, “书在”, decision 125).
        let permission = try #require(Self.paragraph("network.permission", locale))
        let offline = try Self.catalogText("No internet connection.", language)
        let quotes = permission.components(separatedBy: "“").dropFirst().compactMap { part in
            part.firstIndex(of: "”").map { String(part[..<$0]) }
        }
        #expect(
            quotes.contains { offline.hasPrefix($0) && offline.count == $0.count + 1 },
            "\(language): \(quotes)")
    }

    /// The message in semibold, then the fix: after a space in English, straight after the
    /// closing quote in Chinese.
    @Test func aTroubleLineJoinsTheMessageAndTheFix() {
        let english = OpenAICompatibleGuideView.troubleLine(message: "“A.”", fix: "B.", locale: Self.english)
        #expect(String(english.characters) == "“A.” B.")
        let chinese = OpenAICompatibleGuideView.troubleLine(message: "“甲。”", fix: "乙。", locale: Self.chinese)
        #expect(String(chinese.characters) == "“甲。”乙。")
        #expect(english.runs.count == 2)
    }

    // MARK: - No OpenAI in the Chinese UI

    /// Decision 124: no zh-Hans value of the three catalogs names OpenAI, in any case,
    /// variations included, except the guide's (comment "Server guide:"), and of those only
    /// its first sentence. A key whose key or English value names OpenAI must have a zh-Hans
    /// entry: without one the Chinese UI shows the English.
    @Test func noOtherChineseTextNamesOpenAI() throws {
        var allowed: [String] = []
        for name in ["Localizable.xcstrings", "InfoPlist.xcstrings", "AppShortcuts.xcstrings"] {
            for (key, value) in try Self.catalog(name) {
                let entry = try #require(value as? [String: Any], "\(key)")
                let localizations = entry["localizations"] as? [String: Any]
                let chinese = localizations?["zh-Hans"]
                let english = localizations?["en"].map(Self.values(in:)) ?? []
                if chinese == nil, ([key] + english).contains(where: { $0.lowercased().contains("openai") }) {
                    Issue.record("\(name): “\(key)” names OpenAI and has no zh-Hans")
                }
                guard let chinese else { continue }
                guard Self.values(in: chinese).contains(where: { $0.lowercased().contains("openai") }) else { continue }
                if (entry["comment"] as? String)?.hasPrefix("Server guide:") == true {
                    allowed.append(key)
                } else {
                    Issue.record("\(name): the zh-Hans of “\(key)” names OpenAI")
                }
            }
        }
        #expect(allowed.count == 1)
        #expect(allowed.first?.hasPrefix("An OpenAI-compatible server is") == true)
    }

    /// The renamed type and the Add Voice line in Chinese.
    @Test func theChineseNamesTheTypeWithoutOpenAI() throws {
        #expect(try Self.catalogText("OpenAI-Compatible", "zh-Hans") == "自定义语音服务器")
        #expect(try Self.catalogText("Your own or an online server with OpenAI's speech API.", "zh-Hans") == "自己搭建或在线的语音服务，需兼容标准语音接口。")
        #expect(String(localized: CloudProviderDescriptor.openAICompatible.summary).isEmpty == false)
        #expect(CloudProviderDescriptor.openAICompatible.summary.key == "Your own or an online server with OpenAI's speech API.")
    }
}
