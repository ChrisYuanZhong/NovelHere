import Foundation
import SwiftUI
import Testing
@testable import NovelHere

/// A search hit's match is emphasized in its snippet, widened to whole characters when the
/// search's code-unit match ends inside one.
struct SearchHitEmphasisTests {
    /// The emphasized part of the snippet.
    private func bold(_ snippet: String, _ match: Range<Int>) -> String {
        let text = SearchHitRow.emphasized(snippet, match: match)
        return text.runs
            .filter { $0[AttributeScopes.SwiftUIAttributes.FontAttribute.self] != nil }
            .map { String(text[$0.range].characters) }
            .joined()
    }

    @Test func theMatchIsEmphasized() {
        #expect(bold("abc def", 4..<7) == "def")
    }

    @Test func aMatchEndingBeforeACombiningMarkTakesTheWholeCharacter() {
        // "q" with a combining acute (no precomposed form), then "z".
        let snippet = "xq\u{301}z"
        #expect(bold(snippet, 1..<2) == "q\u{301}")
    }

    @Test func aMatchEndingBeforeAVariationSelectorTakesTheWholeCharacter() {
        let snippet = "前\u{845B}\u{E0100}后"
        #expect(bold(snippet, 1..<2) == "\u{845B}\u{E0100}")
    }

    @Test func aMatchOutsideTheSnippetLeavesItPlain() {
        #expect(bold("abc", 2..<9) == "")
    }
}
