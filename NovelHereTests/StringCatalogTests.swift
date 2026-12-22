import Foundation
import Testing

/// What the string catalog's text keeps to as a whole. The keys are the code's own text, with
/// the keyboard's straight apostrophe; what a reader sees comes from the English value.
struct StringCatalogTests {
    /// Every text of `language` under each key: the plain one, or each of its variations.
    private static func texts(_ language: String, target: String = "NovelHere") throws -> [(key: String, text: String)] {
        // The source catalog, beside the tests in the repository (the simulator reads the
        // Mac's files).
        let catalog = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("\(target)/Localizable.xcstrings")
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [String: Any]
        let strings = try #require(root?["strings"] as? [String: [String: Any]])
        return strings.flatMap { key, entry in
            let localizations = entry["localizations"] as? [String: Any]
            guard let localization = localizations?[language] else { return [(key, key)] }
            return values(in: localization).map { (key, $0) }
        }
    }

    private static func values(in node: Any) -> [String] {
        guard let node = node as? [String: Any] else { return [] }
        let own = (node["stringUnit"] as? [String: Any])?["value"] as? String
        return (own.map { [$0] } ?? []) + node.values.flatMap(values)
    }

    /// As in the system's own text: "Couldn’t", never "Couldn't". A new string gets an
    /// English value in the catalog when its key has an apostrophe.
    @Test func englishHasTypographicApostrophes() throws {
        let texts = try Self.texts("en")
        #expect(texts.count > 1_000)
        for (key, text) in try texts + Self.texts("en", target: "NovelHereWidgets") {
            #expect(!text.contains("'"), "\(key)")
        }
    }
}
