import Foundation
import Testing
import TTSPlanning
@testable import NovelHere

/// The replacement editor's draft (decision 121): what it saves, and what keeps it from
/// being saved.
@MainActor struct ReplacementDraftTests {
    @Test func aNewDraftCannotSaveUntilFindIsTyped() {
        var draft = ReplacementDraft(new: .text)
        #expect(draft.problem() == .emptyFind)
        #expect(!draft.canSave)
        draft.find = "修练"
        #expect(draft.problem() == nil)
        #expect(draft.canSave)
    }

    /// A space at either end is part of what is found, and one space alone is something to
    /// find.
    @Test func findIsNotTrimmed() {
        var draft = ReplacementDraft(new: .text)
        draft.find = " Sponsored "
        #expect(draft.rule(id: UUID(), bookID: "b").pattern == " Sponsored ")
        draft.find = " "
        #expect(draft.canSave)
        #expect(draft.rule(id: UUID(), bookID: "b").pattern == " ")
    }

    /// Nothing in Replace With is a rule that deletes; a space is saved as a space, which the
    /// library puts there.
    @Test func anEmptyReplacementOrASpaceCanBeSaved() {
        var draft = ReplacementDraft(kind: .text, find: "（求月票）", replacement: "", isRegex: false)
        #expect(draft.canSave)
        #expect(draft.rule(id: UUID(), bookID: "b").replacement.isEmpty)
        draft.replacement = " "
        #expect(draft.canSave)
        #expect(draft.rule(id: UUID(), bookID: "b").replacement == " ")
    }

    @Test func anInvalidExpressionIsNamed() {
        var draft = ReplacementDraft(kind: .text, find: "第(\\d+页", replacement: "", isRegex: true)
        #expect(draft.problem() == .invalidRegex)
        // The same letters as plain text are something to find.
        draft.isRegex = false
        #expect(draft.problem() == nil)
    }

    @Test(arguments: ["^", "$", "\\b", "(?=他)", "()", "x{0}", "^$", "[\\s\\S]*?", ".*?"])
    func anExpressionThatFindsNoTextIsRefused(pattern: String) {
        let draft = ReplacementDraft(kind: .text, find: pattern, replacement: "x", isRegex: true)
        #expect(draft.problem() == .findsNoText)
        #expect(!draft.canSave)
    }

    /// May match nothing, but matches text too: the library skips the empty matches.
    @Test(arguments: ["x*", "！*", "祂*", "\\d*", "[\\s\\S]*", "^.*$", "^广告[\\s\\S]*?结束$", "(?:求月票)?", "\\s*"])
    func anExpressionThatAlsoFindsTextIsAllowed(pattern: String) {
        let draft = ReplacementDraft(kind: .text, find: pattern, replacement: "", isRegex: true)
        #expect(draft.problem() == nil)
    }

    /// A blank line of spaces, full-width ones too, an emoji and full-width letters are in
    /// the sample: an expression for them is not one that finds no text, also in a chapter
    /// that happens to have none.
    @Test(arguments: ["^\\s*$", "^[ 　]*$", "^ *$", "^　*$", "^[\\t\u{00A0}]*$", "[😀🎉]*", "[Ａ-Ｚ０-９]*"])
    func anExpressionForABlankLineOrASymbolIsAllowed(pattern: String) {
        let draft = ReplacementDraft(kind: .text, find: pattern, replacement: "", isRegex: true)
        #expect(!ReplacementDraft.findsOnlyNothing(pattern, kind: .text))
        #expect(draft.problem() == nil)
        #expect(draft.problem(matches: 0) == nil)
    }

    /// Characters named by code or by property may be ones the sample lacks: the sample is
    /// not asked, and the count under Find speaks.
    @Test(arguments: [
        "\\x{7942}*", "[\\x{1F300}-\\x{1FAFF}]*", "\\p{Extended_Pictographic}*", "\\P{L}*", "\\u7942*", "\\N{BULLET}*",
        "[\\U0001F300-\\U0001FAFF]*", "\\cI*", "\\011*",
    ])
    func anExpressionOfCharactersNamedByCodeIsNotRefused(pattern: String) {
        let draft = ReplacementDraft(kind: .text, find: pattern, replacement: "", isRegex: true)
        #expect(ReplacementDraft.namesCharactersByCode(pattern))
        #expect(draft.check() == ReplacementDraft.FindCheck())
        #expect(draft.problem(matches: 0) == nil)
        #expect(draft.problem(matches: nil) == nil)
    }

    @Test func onlyAnEscapeNamesACharacterByCode() {
        for pattern in ["x", "u+", "p{2}", "\\\\x", "\\\\p{L}", "\\d\\s\\b\\w", "(\\d)\\1", "\\.\\*", "N", "\\"] {
            #expect(!ReplacementDraft.namesCharactersByCode(pattern), "\(pattern)")
        }
        // An escaped backslash before a real escape.
        #expect(ReplacementDraft.namesCharactersByCode("\\\\\\x41"))
        // What only finds places is refused as before, escapes or not.
        #expect(ReplacementDraft(kind: .text, find: "(?=\\\\x)", replacement: "", isRegex: true).problem() == .findsNoText)
    }

    // MARK: - The check the editor keeps

    /// An empty Find and plain text need no expression compiled: the editor reads them
    /// while it draws. An expression's check is nil there, whatever its letters.
    @Test func onlyAnExpressionNeedsTheSlowCheck() {
        #expect(ReplacementDraft(new: .text).quickCheck == ReplacementDraft.FindCheck(problem: .emptyFind))
        #expect(ReplacementDraft(kind: .text, find: "", replacement: "", isRegex: true).quickCheck?.problem == .emptyFind)
        #expect(ReplacementDraft(kind: .text, find: "第(\\d+页", replacement: "", isRegex: false).quickCheck == ReplacementDraft.FindCheck())
        for find in ["第(\\d+页", "^", "修练", "(\\w+\\s?)+$"] {
            #expect(ReplacementDraft(kind: .text, find: find, replacement: "", isRegex: true).quickCheck == nil, "\(find)")
        }
    }

    /// The problem made of a kept check is the one the draft finds by itself, for every
    /// count; making it compiles nothing, so an invalid check can be handed in for any draft.
    @Test func aKeptCheckGivesTheSameProblem() {
        let finds = ["", "修练", "第(\\d+页", "^", "x*", "(?<=甲)乙*", "\\x{7942}*", "^\\s*$"]
        for find in finds {
            for isRegex in [false, true] {
                for kind in ReplacementDraft.Kind.allCases {
                    let draft = ReplacementDraft(kind: kind, find: find, replacement: "", isRegex: isRegex)
                    let check = draft.check()
                    for matches in [nil, 0, 2] {
                        #expect(draft.problem(check, matches: matches) == draft.problem(matches: matches), "\(find)")
                    }
                }
            }
        }
        let draft = ReplacementDraft(kind: .text, find: "修练", replacement: "", isRegex: true)
        #expect(draft.problem(ReplacementDraft.FindCheck(problem: .invalidRegex)) == .invalidRegex)
        #expect(draft.problem(ReplacementDraft.FindCheck(findsOnlyNothing: true), matches: 0) == .findsNoText)
        #expect(draft.problem(ReplacementDraft.FindCheck(findsOnlyNothing: true), matches: 1) == nil)
    }

    /// The check is free of the main actor, where the editor runs it, and bounded: a
    /// runaway expression is left undecided, not refused.
    @Test func anExpressionIsCheckedOffTheMainActor() async {
        let slow = ReplacementDraft(kind: .text, find: "(\\w+\\s?)+$", replacement: "", isRegex: true)
        let invalid = ReplacementDraft(kind: .text, find: "第(\\d+页", replacement: "", isRegex: true)
        let checks = await Task.detached { [slow.check(), invalid.check()] }.value
        #expect(checks == [ReplacementDraft.FindCheck(), ReplacementDraft.FindCheck(problem: .invalidRegex)])
    }

    /// The symbols are only letters while Regular Expression is off.
    @Test func plainTextIsNeverAnExpressionThatFindsNoText() {
        #expect(ReplacementDraft(kind: .text, find: "^", replacement: "", isRegex: false).problem() == nil)
    }

    /// An expression whose text stands neither in the sample nor in its own letters (乙
    /// right after 甲) finds none there; the chapter's count settles it.
    @Test func aCountOfMatchesOverrulesTheSample() {
        let draft = ReplacementDraft(kind: .text, find: "(?<=甲)乙*", replacement: "", isRegex: true)
        #expect(draft.problem() == .findsNoText)
        #expect(draft.problem(matches: 0) == .findsNoText)
        #expect(draft.problem(matches: 3) == nil)
    }

    @Test func kindsMapToScopes() {
        #expect(ReplacementDraft.Kind.text.scope == .displayAndTTS)
        #expect(ReplacementDraft.Kind.pronunciation.scope == .ttsOnly)
        for scope in ReplacementRule.Scope.allCases {
            #expect(ReplacementDraft.Kind(scope).scope == scope)
        }
    }

    @Test func anEditedRuleKeepsItsIdAndBook() {
        let saved = ReplacementRule(
            pattern: "单雄", replacement: "善雄", isRegex: false, scope: .ttsOnly, isEnabled: false, bookID: "book")
        var draft = ReplacementDraft(saved)
        #expect(draft.kind == .pronunciation)
        #expect(!draft.isEnabled)
        #expect(draft.rule(id: saved.id, bookID: "book") == saved)
        draft.replacement = "扇雄"
        draft.kind = .text
        let changed = draft.rule(id: saved.id, bookID: "book")
        #expect(changed.id == saved.id)
        #expect(changed.bookID == "book")
        #expect(changed.scope == .displayAndTTS)
        #expect(changed.replacement == "扇雄")
    }

    @Test func everyFieldIsAChange() {
        let saved = ReplacementDraft(kind: .text, find: "a", replacement: "b", isRegex: false)
        var draft = saved
        #expect(draft == saved)
        draft.find = "a "
        #expect(draft != saved)
        draft = saved
        draft.replacement = ""
        #expect(draft != saved)
        draft = saved
        draft.isRegex = true
        #expect(draft != saved)
        draft = saved
        draft.kind = .pronunciation
        #expect(draft != saved)
        draft = saved
        draft.isEnabled = false
        #expect(draft != saved)
    }

    /// `^` and `$` stand for each line's ends in a text rule, as the library compiles it.
    @Test func aTextRulesAnchorsAreThoseOfALine() {
        #expect(!ReplacementDraft.findsOnlyNothing("^The quick.*DOG$", kind: .text))
        #expect(!ReplacementDraft.findsOnlyNothing("fox", kind: .pronunciation))
        #expect(ReplacementDraft.findsOnlyNothing("^", kind: .pronunciation))
    }
}
