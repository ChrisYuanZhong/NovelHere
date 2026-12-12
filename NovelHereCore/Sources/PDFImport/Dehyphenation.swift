import Foundation
import NaturalLanguage

/// Whether a hyphen at the end of a line split a word (and goes) or belongs to it (and
/// stays), for words of the alphabets that break words with a hyphen (Latin, Greek,
/// Cyrillic and the like).
///
/// The rules, in order:
/// 1. The part on the next line starts with a capital or a digit: the hyphen stays
///    ("Anglo-Saxon", "mid-1990s"). The caller checks this before asking.
/// 2. The book writes the hyphenated form within a line elsewhere ("e-mail"): it stays.
/// 3. The joined word is known, from the book's own words or the system's English word
///    list: the hyphen goes ("hyphen-" + "ation").
/// 4. Both parts are known words of two letters or more: it stays ("well-" + "known",
///    "mother-in-" + "law").
/// 5. Otherwise the hyphen goes: a line-end hyphen in a typeset book is far more often a
///    break inside a word ("uncharacteristi-" + "cally") than a compound.
///
/// The book's words are the words written whole within lines, so the pieces of split words
/// do not count. The system's list is `NLEmbedding`'s English vocabulary (lowercase, with
/// inflections; about 57,000 words on macOS 27), loaded only when a book has a candidate;
/// other languages have the book's own words only.
struct Dehyphenator {
    private var bookWords: Set<String>
    private var bookCompounds: Set<String>
    private let lexicon: @Sendable (String) -> Bool

    init(bookWords: Set<String>, bookCompounds: Set<String>, lexicon: @escaping @Sendable (String) -> Bool = SystemLexicon.contains) {
        self.bookWords = bookWords
        self.bookCompounds = bookCompounds
        self.lexicon = lexicon
    }

    /// True when the hyphen between `first` (before the line break) and `second` (after
    /// it) goes and the parts join into one word.
    func joins(_ first: String, _ second: String) -> Bool {
        let first = first.lowercased()
        let second = second.lowercased()
        guard !first.isEmpty, !second.isEmpty else { return false }
        if bookCompounds.contains(first + "-" + second) { return false }
        let joined = first + second
        if bookWords.contains(joined) || lexicon(joined) { return true }
        func known(_ word: String) -> Bool { word.count >= 2 && (bookWords.contains(word) || lexicon(word)) }
        if known(first) && known(second) { return false }
        return true
    }

    /// The words a book writes whole within its lines, and its hyphenated compounds, for
    /// rules 2 to 4. The first word of a line after a line-end hyphen and the last word
    /// before one are left out: they are pieces.
    /// - Throws: `CancellationError` when the task is canceled.
    static func vocabulary(of lines: [String]) throws -> (words: Set<String>, compounds: Set<String>) {
        var words = Set<String>()
        var compounds = Set<String>()
        var previousEndsWithHyphen = false
        for (index, line) in lines.enumerated() {
            if index % 4_096 == 0 { try Task.checkCancellation() }
            let tokens = line.split(whereSeparator: { $0.isWhitespace })
            let endsWithHyphen = line.last.map(isHyphen) ?? false
            for (index, token) in tokens.enumerated() {
                if index == 0 && previousEndsWithHyphen { continue }
                if index == tokens.count - 1 && endsWithHyphen { continue }
                let trimmed = token.drop { !$0.isLetter }.reversed().drop { !$0.isLetter }.reversed()
                let word = String(trimmed).lowercased()
                guard !word.isEmpty, word.count <= 40 else { continue }
                let parts = word.split(separator: "-", omittingEmptySubsequences: false)
                if parts.count == 1 {
                    if word.allSatisfy(isWordLetter) { words.insert(word) }
                } else if parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(isWordLetter) }) {
                    compounds.insert(word)
                    // "well-known" also writes "well" and "known" whole.
                    for part in parts { words.insert(String(part)) }
                }
            }
            previousEndsWithHyphen = endsWithHyphen
            if words.count > 200_000 { break }
        }
        return (words, compounds)
    }

    static func isHyphen(_ character: Character) -> Bool { character == "-" || character == "\u{2010}" }

    /// A letter of an alphabet (Latin, Greek, Cyrillic, ...): not a CJK character, which
    /// lines break between without a hyphen.
    static func isWordLetter(_ character: Character) -> Bool {
        guard character.isLetter, let scalar = character.unicodeScalars.first else { return false }
        return !CJK.isWide(scalar)
    }
}

/// The system's English word list, loaded once, on first use.
enum SystemLexicon {
    /// Only read under `lock`.
    nonisolated(unsafe) private static let embedding: NLEmbedding? = NLEmbedding.wordEmbedding(for: .english)
    private static let lock = NSLock()

    @Sendable static func contains(_ word: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return embedding?.contains(word.lowercased()) ?? false
    }
}
