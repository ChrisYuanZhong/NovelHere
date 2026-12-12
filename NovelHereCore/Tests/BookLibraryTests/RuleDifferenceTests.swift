import Foundation
import ListeningShared
import Testing
import TTSPlanning

/// Decision 121: what a change of the rules means for each book, worked out from the rules
/// in effect before and after it.
@Suite struct RuleDifferenceTests {
    static func text(_ pattern: String, _ replacement: String = "x", bookID: String? = "a") -> ReplacementRule {
        ReplacementRule(pattern: pattern, replacement: replacement, scope: .displayAndTTS, bookID: bookID)
    }

    static func speech(_ pattern: String, _ replacement: String = "x", bookID: String? = "a") -> ReplacementRule {
        ReplacementRule(pattern: pattern, replacement: replacement, scope: .ttsOnly, bookID: bookID)
    }

    static func changes(_ old: [ReplacementRule], _ new: [ReplacementRule]) -> [BookTextChange] {
        RuleDifference.changes(old: old, new: new)
    }

    @Test func aTextRuleAddedEditedOrRemovedChangesTheBooksText() {
        let rule = Self.text("甲")
        #expect(Self.changes([], [rule]) == [.textChanged(bookID: "a")])
        #expect(Self.changes([rule], []) == [.textChanged(bookID: "a")])
        for edit in [\ReplacementRule.pattern, \.replacement] {
            var edited = rule
            edited[keyPath: edit] = "乙"
            #expect(Self.changes([rule], [edited]) == [.textChanged(bookID: "a")])
        }
        var regex = rule
        regex.isRegex = true
        #expect(Self.changes([rule], [regex]) == [.textChanged(bookID: "a")])
        #expect(RuleDifference.kind(old: [rule], new: [regex], bookID: "a") == .text)
        #expect(RuleDifference.kind(old: [rule], new: [regex], bookID: "b") == nil)
    }

    @Test func aPronunciationRuleChangesOnlyWhatIsSpoken() {
        let rule = Self.speech("甲")
        #expect(Self.changes([], [rule]) == [.rulesChanged(bookID: "a")])
        #expect(Self.changes([rule], []) == [.rulesChanged(bookID: "a")])
        // With a text rule of the same book changing too, the text change says it all.
        #expect(Self.changes([], [rule, Self.text("乙")]) == [.textChanged(bookID: "a")])
        #expect(RuleDifference.kind(old: [], new: [rule], bookID: "a") == .speech)
    }

    @Test func reorderingCountsWithinAScopeOnly() {
        let one = Self.text("甲"), two = Self.text("乙"), said = Self.speech("丙"), alsoSaid = Self.speech("丁")
        #expect(Self.changes([one, two, said], [two, one, said]) == [.textChanged(bookID: "a")])
        #expect(Self.changes([one, said, alsoSaid], [one, alsoSaid, said]) == [.rulesChanged(bookID: "a")])
        // A text rule moved past a pronunciation: text rules run first whatever the order.
        #expect(Self.changes([one, said, two], [one, two, said]).isEmpty)
    }

    @Test func turningARuleOffOrOnIsRemovingOrAddingIt() {
        let rule = Self.text("甲")
        var off = rule
        off.isEnabled = false
        #expect(Self.changes([rule], [off]) == [.textChanged(bookID: "a")])
        #expect(Self.changes([off], [rule]) == [.textChanged(bookID: "a")])
        var spoken = Self.speech("乙")
        let on = spoken
        spoken.isEnabled = false
        #expect(Self.changes([spoken], [on]) == [.rulesChanged(bookID: "a")])
    }

    @Test func aRuleChangingScopeChangesTheText() {
        let rule = Self.text("甲")
        var spoken = rule
        spoken.scope = .ttsOnly
        #expect(Self.changes([rule], [spoken]) == [.textChanged(bookID: "a")])
        #expect(Self.changes([spoken], [rule]) == [.textChanged(bookID: "a")])
    }

    @Test func whatIsNotInEffectChangesNothing() {
        let rule = Self.text("甲"), spoken = Self.speech("乙")
        // Another id for the same rule.
        var renewed = rule
        renewed.id = UUID()
        #expect(Self.changes([rule, spoken], [renewed, spoken]).isEmpty)
        // A disabled rule added, edited, moved and removed.
        var off = Self.text("丙")
        off.isEnabled = false
        var editedOff = off
        editedOff.pattern = "丁"
        #expect(Self.changes([rule, spoken], [off, rule, spoken]).isEmpty)
        #expect(Self.changes([off, rule, spoken], [rule, editedOff, spoken]).isEmpty)
        #expect(Self.changes([rule, editedOff, spoken], [rule, spoken]).isEmpty)
        #expect(Self.changes([], []).isEmpty)
        #expect(Self.changes([rule, spoken], [rule, spoken]).isEmpty)
    }

    @Test func aGlobalRuleConcernsEveryBook() {
        let own = Self.text("甲"), ownSpoken = Self.speech("乙", bookID: "b")
        let global = Self.text("丙", bookID: nil), globalSpoken = Self.speech("丁", bookID: nil)
        // A global text rule: one change for every book, nothing per book beside it.
        #expect(Self.changes([own, ownSpoken], [own, ownSpoken, global]) == [.textChanged(bookID: nil)])
        #expect(Self.changes([global], [global, own, Self.speech("戊", bookID: nil)]) == [.rulesChanged(bookID: nil), .textChanged(bookID: "a")])
        // A global pronunciation: every book's speech; a book whose text changed with it is
        // named as well, one whose speech changed with it is not.
        #expect(Self.changes([own], [own, globalSpoken]) == [.rulesChanged(bookID: nil)])
        #expect(Self.changes([], [globalSpoken, ownSpoken]) == [.rulesChanged(bookID: nil)])
        #expect(Self.changes([], [globalSpoken, ownSpoken, own]) == [.rulesChanged(bookID: nil), .textChanged(bookID: "a")])
    }

    @Test func booksAreToldApartAndInOrder() {
        let a = Self.text("甲", bookID: "a"), b = Self.speech("乙", bookID: "b"), c = Self.text("丙", bookID: "c")
        #expect(Self.changes([], [c, b, a]) == [.textChanged(bookID: "a"), .rulesChanged(bookID: "b"), .textChanged(bookID: "c")])
        #expect(Self.changes([a, b, c], [a, c]) == [.rulesChanged(bookID: "b")])
        // A book's rule against a global one: the order in the book's own list counts.
        let global = Self.text("丁", bookID: nil)
        #expect(Self.changes([a, global, c], [global, a, c]) == [.textChanged(bookID: "a")])
        #expect(Self.changes([a, global, c], [a, c, global]) == [.textChanged(bookID: "c")])
    }
}
