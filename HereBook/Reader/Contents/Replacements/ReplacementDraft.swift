import Foundation
import TTSPlanning

/// A replacement as its editor holds it (decision 121): every field is a change until the
/// checkmark, which saves them in one write (`BookReplacements.save`). Pure, and free of the
/// main actor: the editor has an expression checked off it (`check`).
///
/// - Find is kept exactly as typed: a space at either end is part of what is found.
/// - Replace With may be empty, which deletes what is found (for a pronunciation: it is not
///   read aloud), or a space, which is put there as a space.
nonisolated struct ReplacementDraft: Hashable, Sendable {
    /// The two kinds of rule the Replacements page lists, each in its own section.
    nonisolated enum Kind: Hashable, CaseIterable, Sendable {
        /// A text replacement: shown in the reading text of the whole book and read aloud.
        case text
        /// A pronunciation: used for speech only.
        case pronunciation

        var scope: ReplacementRule.Scope {
            switch self {
            case .text: .displayAndTTS
            case .pronunciation: .ttsOnly
            }
        }

        init(_ scope: ReplacementRule.Scope) {
            switch scope {
            case .displayAndTTS: self = .text
            case .ttsOnly: self = .pronunciation
            }
        }
    }

    /// Why the draft can't be saved.
    nonisolated enum Problem: Equatable, Sendable {
        /// Nothing to find.
        case emptyFind
        /// Regular Expression is on and Find is not one.
        case invalidRegex
        /// The expression finds places but no text (`^`, `\b`, a lookahead alone): the
        /// library skips a match of no text, so the rule could never change anything.
        case findsNoText
    }

    var kind: Kind
    var find = ""
    var replacement = ""
    var isRegex = false
    var isEnabled = true

    /// A new rule of `kind`, with nothing typed.
    init(new kind: Kind) {
        self.kind = kind
    }

    init(kind: Kind, find: String, replacement: String, isRegex: Bool, isEnabled: Bool = true) {
        self.kind = kind
        self.find = find
        self.replacement = replacement
        self.isRegex = isRegex
        self.isEnabled = isEnabled
    }

    /// A saved rule, to edit.
    init(_ rule: ReplacementRule) {
        self.init(
            kind: Kind(rule.scope), find: rule.pattern, replacement: rule.replacement, isRegex: rule.isRegex,
            isEnabled: rule.isEnabled)
    }

    /// The rule the draft saves: `id` is the saved rule's when one is edited, so it keeps its
    /// place in the order. Nothing is trimmed.
    func rule(id: UUID, bookID: String) -> ReplacementRule {
        ReplacementRule(
            id: id, pattern: find, replacement: replacement, isRegex: isRegex, scope: kind.scope, isEnabled: isEnabled,
            bookID: bookID)
    }

    /// What Find's letters say of it (decision 121). For a regular expression this takes
    /// compiling it and matching it against a sample, so the editor works it out once for
    /// each Find, off the main actor, and never while it draws (`check`).
    nonisolated struct FindCheck: Equatable, Sendable {
        /// `.emptyFind` or `.invalidRegex`; nil when Find can be compiled.
        var problem: Problem?
        /// The expression finds places but no text in the sample (`findsOnlyNothing`).
        var findsOnlyNothing = false
    }

    /// The check that takes no regular expression: of an empty Find and of plain text. Nil
    /// for an expression, which `check()` has to compile.
    var quickCheck: FindCheck? {
        if find.isEmpty { return FindCheck(problem: .emptyFind) }
        return isRegex ? nil : FindCheck()
    }

    /// What Find's letters say of it. Compiles an expression and matches it against the
    /// sample (bounded, `findsOnlyNothing`): not for the main actor while someone types.
    func check() -> FindCheck {
        if let quickCheck { return quickCheck }
        do throws(ReplacementRule.ValidationError) {
            try rule(id: Self.probeID, bookID: "").validate()
        } catch {
            switch error {
            case .emptyPattern: return FindCheck(problem: .emptyFind)
            case .invalidRegex: return FindCheck(problem: .invalidRegex)
            }
        }
        // An expression that names characters by code or by property may find text the
        // sample does not hold; it is not refused on the sample's word.
        let findsOnlyNothing = !Self.namesCharactersByCode(find) && Self.findsOnlyNothing(find, kind: kind)
        return FindCheck(findsOnlyNothing: findsOnlyNothing)
    }

    /// What keeps the draft from being saved, nil when nothing does, given what `check()`
    /// said of its Find. Compiles nothing.
    ///
    /// - Parameter matches: how many times the draft's Find matches in the chapter on screen,
    ///   when that is known. An expression that finds text there is not one that finds none,
    ///   whatever `Self.findsOnlyNothing` made of it.
    func problem(_ check: FindCheck, matches: Int? = nil) -> Problem? {
        if let problem = check.problem { return problem }
        if isRegex, (matches ?? 0) == 0, check.findsOnlyNothing { return .findsNoText }
        return nil
    }

    /// What keeps the draft from being saved, nil when nothing does: `problem(_:matches:)`
    /// of `check()`, so with its cost.
    func problem(matches: Int? = nil) -> Problem? {
        problem(check(), matches: matches)
    }

    /// The checkmark may save the draft, as far as the draft alone can tell.
    var canSave: Bool { problem() == nil }

    private static let probeID = UUID()

    // MARK: - Expressions that find no text

    /// A sample of what a book holds: Latin letters of both cases, digits, ASCII and Chinese
    /// punctuation, Chinese characters, full-width letters and digits, emoji, spaces, a tab,
    /// line breaks, and lines of nothing but spaces (ASCII ones, full-width ones, both, and a
    /// tab with a no-break space), so that an expression for a blank line (`^\s*$`, `^　*$`)
    /// finds one. Every other line starts with a character that is not a space.
    static let sample = [
        "The quick brown fox jumps over a lazy dog. THE QUICK BROWN FOX JUMPS OVER A LAZY DOG",
        "0123456789 !\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~ \t é ñ ü",
        "山高水远，风轻云淡。“他说：‘好！’”（完）……——、；？《书》【注】〈一〉「二」『三』·～",
        "ＡＢＣｘｙｚ０１２３４５６７８９ 😀🎉👍❤️",
        "   ",
        "\u{3000}\u{3000}",
        " \u{3000} ",
        "\t\u{00A0}",
        "End.",
    ].joined(separator: "\n")

    /// True when `pattern` names a character by its code or by a property (`\x{7942}`,
    /// `\u4E00`, `\p{Han}`, `\N{BULLET}`, `\cI`, `\012`): such an expression can find
    /// text that neither the sample nor its own letters hold, so the sample says nothing of
    /// it (decision 121). A backslash that is itself escaped (`\\x`) names nothing.
    static func namesCharactersByCode(_ pattern: String) -> Bool {
        var isEscaped = false
        for character in pattern {
            if isEscaped {
                if "xuUpPNc0".contains(character) { return true }
                isEscaped = false
            } else if character == "\\" {
                isEscaped = true
            }
        }
        return false
    }

    /// True when `pattern`, a valid regular expression, finds places in a sample text but no
    /// text at any of them: `^`, `$`, `\b`, `(?=x)`, `()`, and a lazy `.*?` with nothing after
    /// it, which always takes nothing. An expression that may match
    /// nothing but also matches text (`x*`) is not one of these: the library skips its empty
    /// matches and uses the others.
    ///
    /// The sample is `Self.sample`, an empty line and the pattern itself, so that an expression of
    /// characters the sample lacks (`祂*`) finds them there. One whose text stands in neither
    /// (`(?<=甲)乙*`) is still taken for one that finds no text, until the editor's count
    /// shows that it does (`problem(_:matches:)`); one that names its characters by code is
    /// not asked here at all (`check`).
    ///
    /// Bounded: an expression still matching after 50 ms, or whose task was canceled, is
    /// left to the library's count, which has its own time limit.
    static func findsOnlyNothing(_ pattern: String, kind: Kind) -> Bool {
        // As the library compiles it (`ReplacementRule.regexOptions`): a text rule sees a
        // whole chapter, where ^ and $ stand for each line's start and end.
        let options: NSRegularExpression.Options = kind == .text ? [.anchorsMatchLines] : []
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return false }
        let text = sample + "\n\n" + pattern + "\n"
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(50))
        var findsPlaces = false
        var findsText = false
        regex.enumerateMatches(
            in: text, options: [.reportProgress], range: NSRange(location: 0, length: (text as NSString).length)
        ) { result, _, stop in
            if ContinuousClock.now >= deadline || Task.isCancelled {
                // Undecided: not refused here.
                findsText = true
                stop.pointee = true
                return
            }
            guard let result, result.range.location != NSNotFound else { return }
            findsPlaces = true
            if result.range.length > 0 {
                findsText = true
                stop.pointee = true
            }
        }
        return findsPlaces && !findsText
    }
}
