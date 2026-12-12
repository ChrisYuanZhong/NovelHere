import Foundation
import TTSPlanning

/// What a change of the user's replacement rules means for the text of each book (decision
/// 118): which books show another text, and which only speak another one. Pure.
///
/// `BookLibrary.rulesChanged` is the one place that classifies a change (it holds the rules
/// its chapters were made with); the fakes of tests classify the same way.
///
/// The rules that count for a book are its ACTIVE ones: the enabled rules that are global or
/// the book's own, in the user's order. They are compared by what they do, `(pattern,
/// replacement, isRegex)`, separately for the text rules ("显示 + 朗读") and the
/// pronunciation rules ("仅朗读"). A rule's id, a disabled rule, and the order of a text rule
/// against a pronunciation rule do not count: the text rules run first, over the chapter, the
/// pronunciation rules afterwards, per sentence.
public enum RuleDifference {
    /// What changed for one book.
    public enum Kind: Sendable, Equatable {
        /// The active text rules differ: the shown text, and with it the sentences, may.
        case text
        /// Only the active pronunciation rules differ: the TTS text may, nothing else.
        case speech
    }

    /// What going from `old` to `new` (each every rule of the user) means for book `bookID`;
    /// nil for the books without rules of their own. Nil when nothing in effect changed.
    public static func kind(old: [ReplacementRule], new: [ReplacementRule], bookID: String?) -> Kind? {
        let before = Active(old, bookID: bookID)
        let after = Active(new, bookID: bookID)
        if before.text != after.text { return .text }
        return before.speech != after.speech ? .speech : nil
    }

    /// The changes to announce for going from `old` to `new`, without repeating for a book
    /// what an announcement for every book already says:
    ///
    /// - The global text rules differ: `.textChanged(nil)` alone.
    /// - Else, if the global pronunciation rules differ: `.rulesChanged(nil)`, and
    ///   `.textChanged(b)` for each book whose own text rules make its text differ.
    /// - Else, for each book with rules of its own in `old` or `new`: `.textChanged(b)` when
    ///   its active text rules differ, `.rulesChanged(b)` when only its pronunciation rules
    ///   do.
    ///
    /// Empty when nothing in effect changed (a rule renamed back, a disabled rule edited, a
    /// rule saved as it was). Books are in the order of their ids.
    public static func changes(old: [ReplacementRule], new: [ReplacementRule]) -> [BookTextChange] {
        var changes: [BookTextChange] = []
        let global = kind(old: old, new: new, bookID: nil)
        switch global {
        case .text: return [.textChanged(bookID: nil)]
        case .speech: changes.append(.rulesChanged(bookID: nil))
        case nil: break
        }
        for bookID in Set((old + new).compactMap(\.bookID)).sorted() {
            switch kind(old: old, new: new, bookID: bookID) {
            case .text: changes.append(.textChanged(bookID: bookID))
            case .speech: if global == nil { changes.append(.rulesChanged(bookID: bookID)) }
            case nil: break
            }
        }
        return changes
    }

    /// What a rule does, whatever its id.
    private struct Effect: Equatable {
        var pattern: String
        var replacement: String
        var isRegex: Bool

        init(_ rule: ReplacementRule) {
            pattern = rule.pattern
            replacement = rule.replacement
            isRegex = rule.isRegex
        }
    }

    /// A book's active rules, by scope.
    private struct Active {
        var text: [Effect]
        var speech: [Effect]

        init(_ rules: [ReplacementRule], bookID: String?) {
            let active = rules.filter { $0.isEnabled && ($0.bookID == nil || $0.bookID == bookID) }
            text = active.filter { $0.scope == .displayAndTTS }.map(Effect.init)
            speech = active.filter { $0.scope == .ttsOnly }.map(Effect.init)
        }
    }
}
