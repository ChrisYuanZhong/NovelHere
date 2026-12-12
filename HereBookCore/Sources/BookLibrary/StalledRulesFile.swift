import Foundation
import TTSPlanning

/// The text rules the library has left out of a book as too slow, kept in the book's
/// directory (`BookFiles.stalledRulesFileName`) so that they stay out across launches
/// (decision 121).
///
/// Without it a rule that is fast in the chapters first read and runs out of time in a far
/// one would be applied again after every launch, until that chapter is touched and the
/// whole book's text flips once more: sentences made in one state are not the sentences of
/// the other, and their audio is bought twice.
///
/// A stall holds for the rules and the text it was found with, so the file says which
/// those were:
///
/// - It names the book's active text rules of that moment (`textRules`), and counts only
///   while they are still the book's: once they differ the rules are tried again, as within
///   one launch (`BookLibrary.applyRuleChange`).
/// - It lies in the book's directory, which a re-import replaces whole and a delete
///   removes: another stored text starts without it. A restyle writes rows only and leaves
///   it, as it leaves the text.
///
/// No database row: the catalog's schema stays as it is. Written when a rule stalls, read
/// once per launch for a book that has text rules, never for a book without.
struct StalledRulesFile: Codable, Equatable {
    /// What a text rule is as far as a stall is concerned: the rule (the ids left out name
    /// rules) and what it does.
    struct TextRule: Codable, Equatable {
        var id: UUID
        var pattern: String
        var replacement: String
        var isRegex: Bool
    }

    /// The rules left out.
    var stalled: [UUID]
    /// The book's active text rules when they were: `textRules(of:bookID:)`.
    var textRules: [TextRule]

    /// A book's active text rules, as `TextReplacer(rules:bookID:)` takes them from every
    /// rule of the user: enabled, "显示 + 朗读", global or the book's own, in order.
    static func textRules(of rules: [ReplacementRule], bookID: String) -> [TextRule] {
        rules
            .filter { $0.isEnabled && $0.scope == .displayAndTTS && ($0.bookID == nil || $0.bookID == bookID) }
            .map { TextRule(id: $0.id, pattern: $0.pattern, replacement: $0.replacement, isRegex: $0.isRegex) }
    }

    /// The file of the book in `directory`; nil when there is none or it cannot be read
    /// (then nothing is known to be left out, and a slow rule is found again).
    static func read(in directory: URL) -> StalledRulesFile? {
        guard let data = try? Data(contentsOf: url(in: directory)) else { return nil }
        return try? JSONDecoder().decode(StalledRulesFile.self, from: data)
    }

    /// Best effort: a stall that could not be written lasts until the app quits.
    func write(in directory: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: Self.url(in: directory), options: .atomic)
    }

    static func remove(in directory: URL) {
        LibraryFiles.remove(url(in: directory))
    }

    private static func url(in directory: URL) -> URL {
        directory.appendingPathComponent(BookFiles.stalledRulesFileName)
    }
}
