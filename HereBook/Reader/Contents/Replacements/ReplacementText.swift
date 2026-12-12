import Foundation
import TTSPlanning

/// The Replacements page's words that are made, not just shown (decision 121): a rule's
/// VoiceOver label, the question before it is removed, and what the editor says under its
/// fields.
enum ReplacementText {
    /// Why a draft can't be saved, under its Find field.
    nonisolated static func message(_ problem: ReplacementDraft.Problem) -> String {
        switch problem {
        case .emptyFind:
            String(localized: "Enter the text to find.", comment: "Replacement editor: Find is empty.")
        case .invalidRegex:
            String(localized: "This isn't a valid regular expression.", comment: "Replacement editor: Regular Expression is on and Find can't be read as one.")
        case .findsNoText:
            String(localized: "This expression only finds empty places, not text, so it can't be used.", comment: "Replacement editor: the regular expression can only match nothing (^, $, a lookahead alone).")
        }
    }

    /// How long a rule's Find or Replace With may be where it is named in a sentence.
    static let namedLength = 40

    /// `text` on one line and at most `namedLength` characters, "…" when it goes on.
    static func named(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > namedLength ? String(line.prefix(namedLength)) + "…" : line
    }

    /// A rule as VoiceOver reads its row: "Replace 修练 with 修炼", "Delete 广告", "Read 单雄
    /// as 善雄", "Don't read 广告 aloud". A text replacement that puts only spaces there
    /// (decision 121: a space is written as a space) is "Replace 广告 with a space", since
    /// a space has no sound of its own.
    static func label(_ rule: ReplacementRule) -> String {
        let find = named(rule.pattern)
        let replacement = named(rule.replacement)
        switch (ReplacementDraft.Kind(rule.scope), rule.replacement.isEmpty) {
        case (.text, false) where rule.replacement.allSatisfy { $0 == " " }:
            return String(localized: "Replace \(find) with a space", comment: "Replacements: the VoiceOver label of a text replacement whose Replace With is only spaces; the text found.")
        case (.text, false):
            return String(localized: "Replace \(find) with \(replacement)", comment: "Replacements: a text replacement's VoiceOver label; the text found, then what replaces it.")
        case (.text, true):
            return String(localized: "Delete \(find)", comment: "Replacements: the VoiceOver label of a text replacement with nothing in Replace With; the text found.")
        case (.pronunciation, false):
            return String(localized: "Read \(find) as \(replacement)", comment: "Replacements: a pronunciation's VoiceOver label; the text found, then how it is read aloud.")
        case (.pronunciation, true):
            return String(localized: "Don't read \(find) aloud", comment: "Replacements: the VoiceOver label of a pronunciation with nothing in Read As; the text found.")
        }
    }

    /// What a row shows in place of an empty Replace With or Read As.
    static func emptyReplacement(_ kind: ReplacementDraft.Kind) -> String {
        switch kind {
        case .text: String(localized: "Deleted", comment: "Replacements: shown in a text replacement's row in place of an empty Replace With: what is found is deleted.")
        case .pronunciation: String(localized: "Not read aloud", comment: "Replacements: shown in a pronunciation's row in place of an empty Read As: what is found is skipped by the voice.")
        }
    }

    /// A row's warning for a rule the library left out of the book (`BookReplacements.stalled`).
    static var tooSlowForBook: String {
        String(localized: "Too slow for this book, so it isn't used. Make it more exact, or turn it off.", comment: "Replacements: the warning in the row of a rule that took too long on a chapter of this book and was left out.")
    }

    /// `text` on one line with the spaces at its ends shown as "␣": Find is kept as typed,
    /// and a space at either end is part of what is found.
    static func visible(_ text: String) -> String {
        let line = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: " ")
        let leading = line.prefix { $0 == " " }.count
        guard leading < line.count else { return String(repeating: "␣", count: line.count) }
        let trailing = line.reversed().prefix { $0 == " " }.count
        return String(repeating: "␣", count: leading) + line.dropFirst(leading).dropLast(trailing)
            + String(repeating: "␣", count: trailing)
    }
}
