import Testing
@testable import NovelHere

/// What the search fields search (`CommittedText`): the field's text once no input method
/// composes in it, each committed text once.
struct CommittedTextTests {
    /// Feeds the field's states in order and returns what is searched.
    private func searches(from start: String = "", _ states: [(String, Bool)]) -> [String] {
        var committed = CommittedText(start)
        return states.compactMap { committed.update(fieldText: $0.0, isComposing: $0.1) }
    }

    /// Pinyin: "rizi" is marked as it is typed, then 日子 is chosen. Only 日子 is searched.
    @Test func pinyinSearchesTheChosenCharactersOnly() {
        let states = [("r", true), ("ri", true), ("riz", true), ("rizi", true), ("日子", false)]
        #expect(searches(states) == ["日子"])
    }

    /// The marked letters committed as they are (the keyboard's Return while composing): the
    /// text is unchanged, and it is searched once the composing ends.
    @Test func lettersCommittedAsTheyAreAreSearched() {
        #expect(searches([("ri", true), ("rizi", true), ("rizi", false)]) == ["rizi"])
    }

    /// Composing after committed text searches nothing until the candidate comes.
    @Test func composingAfterCommittedTextKeepsTheSearch() {
        let states = [("日子", false), ("日子h", true), ("日子hao", true), ("日子好", false)]
        #expect(searches(states) == ["日子", "日子好"])
    }

    /// Composing that is deleted letter by letter leaves the text as it was: nothing new.
    @Test func composingDeletedSearchesNothingNew() {
        let states = [("日", false), ("日z", true), ("日", true), ("日", false)]
        #expect(searches(states) == ["日"])
    }

    /// Without an input method every key searches, as a paste and the clear button do.
    @Test func typingPastingAndClearingSearchAtOnce() {
        let states = [("n", false), ("no", false), ("north wind", false), ("", false)]
        #expect(searches(states) == ["n", "no", "north wind", ""])
    }

    /// The text the field shows first is not searched again, and a change to the same text
    /// (composing that ends in another field) searches nothing.
    @Test func theFirstTextAndRepeatsAreNotSearched() {
        #expect(searches(from: "日子", [("日子", false), ("日子", true), ("日子", false)]).isEmpty)
        // Cleared from where it started.
        #expect(searches(from: "日子", [("", false)]) == [""])
    }
}
