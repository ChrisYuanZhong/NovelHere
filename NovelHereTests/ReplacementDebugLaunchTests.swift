#if DEBUG
import Foundation
import Testing
import TTSPlanning
@testable import NovelHere

/// `-NHOpenContents` and `-NHAddReplacement` (decision 121): how their values are read.
@MainActor struct ReplacementDebugLaunchTests {
    @Test func theContentsOpenOnTheNamedSegment() {
        #expect(DebugLaunch.contentsOpening(from: "contents") == .init(segment: .contents))
        #expect(DebugLaunch.contentsOpening(from: "bookmarks") == .init(segment: .bookmarks))
        #expect(DebugLaunch.contentsOpening(from: "search") == .init(segment: .search))
        #expect(DebugLaunch.contentsOpening(from: "replacements") == .init(segment: .replacements))
        #expect(DebugLaunch.contentsOpening(from: "") == nil)
        #expect(DebugLaunch.contentsOpening(from: "1") == nil)
    }

    @Test func theReplacementsCanOpenAPageOverThemselves() {
        #expect(DebugLaunch.contentsOpening(from: "replacements:new-text") == .init(segment: .replacements, replacements: .newText))
        #expect(
            DebugLaunch.contentsOpening(from: "replacements:new-pronunciation")
                == .init(segment: .replacements, replacements: .newPronunciation))
        #expect(DebugLaunch.contentsOpening(from: "replacements:first") == .init(segment: .replacements, replacements: .first))
        #expect(DebugLaunch.contentsOpening(from: "replacements:guide") == .init(segment: .replacements, replacements: .guide))
        #expect(DebugLaunch.contentsOpening(from: "replacements:other") == nil)
        #expect(DebugLaunch.contentsOpening(from: "search:guide") == nil)
    }

    @Test func eachKindOfRuleIsRead() throws {
        let rules = DebugLaunch.replacements(
            from: "text:修练=修炼\npronunciation:单雄=善雄\nregex-text:第\\d+页=\nregex-pronunciation:(\\d+)级=$1 级", bookID: "book")
        try #require(rules.count == 4)
        #expect(rules.map(\.scope) == [.displayAndTTS, .ttsOnly, .displayAndTTS, .ttsOnly])
        #expect(rules.map(\.isRegex) == [false, false, true, true])
        #expect(rules.map(\.pattern) == ["修练", "单雄", "第\\d+页", "(\\d+)级"])
        #expect(rules.map(\.replacement) == ["修炼", "善雄", "", "$1 级"])
        #expect(rules.allSatisfy { $0.bookID == "book" && $0.isEnabled })
    }

    /// Find runs to the last `=` and is not trimmed.
    @Test func findIsEverythingUpToTheLastEquals() throws {
        let rules = DebugLaunch.replacements(from: "regex-text:(?<=第)\\d+(?=章)=N\ntext: a = b =", bookID: "book")
        try #require(rules.count == 2)
        #expect(rules[0].pattern == "(?<=第)\\d+(?=章)")
        #expect(rules[0].replacement == "N")
        #expect(rules[1].pattern == " a = b ")
        #expect(rules[1].replacement.isEmpty)
    }

    @Test func linesThatAreNoRuleAreLeftOut() {
        #expect(DebugLaunch.replacements(from: "", bookID: "book").isEmpty)
        #expect(DebugLaunch.replacements(from: "text:no equals", bookID: "book").isEmpty)
        #expect(DebugLaunch.replacements(from: "other:a=b", bookID: "book").isEmpty)
        // Nothing to find, and an expression that is none.
        #expect(DebugLaunch.replacements(from: "text:=b", bookID: "book").isEmpty)
        #expect(DebugLaunch.replacements(from: "regex-text:(=b", bookID: "book").isEmpty)
    }

    @Test func theSameReplacementIsNotAddedTwice() {
        let one = ReplacementRule(pattern: "a", replacement: "b", scope: .displayAndTTS, isEnabled: false, bookID: "book")
        var other = ReplacementRule(pattern: "a", replacement: "b", scope: .displayAndTTS, bookID: "book")
        #expect(DebugLaunch.isSameReplacement(one, other))
        other.scope = .ttsOnly
        #expect(!DebugLaunch.isSameReplacement(one, other))
    }
}
#endif
