import Testing
@testable import ListeningCoordinator

/// A long sentence cut into lyric lines (decision 75): Line Length to a line (18 Chinese
/// characters or 40 Latin ones by default), each line filled, nothing lost. The cases below
/// are 20 Chinese characters wide, 44 Latin ones.
@Suite struct LyricLinesTests {
    static let width = 20 * LyricLines.wideWidth

    /// The default: 18 Chinese characters, the 40 Latin ones as wide.
    @Test func theDefaultIsEighteenChineseCharacters() {
        #expect(LyricLines.defaultWidth == 198)
        #expect(LyricLines.split(String(repeating: "长", count: 40)).map(\.count) == [18, 18, 4])
        #expect(LyricLines.split(String(repeating: "aaaa ", count: 20)).map(\.count) == [39, 39, 19])
        #expect(LyricLines.split(String(repeating: "长", count: 40), width: 10 * LyricLines.wideWidth).map(\.count)
            == [10, 10, 10, 10])
    }

    @Test func aShortSentenceIsOneLine() {
        #expect(LyricLines.split("第0章的第0句，写一点文字。", width: Self.width) == ["第0章的第0句，写一点文字。"])
        #expect(LyricLines.split("Short one.", width: Self.width) == ["Short one."])
    }

    /// Chinese: 20 characters to a line, at a clause's end when one leaves the line well
    /// filled; punctuation after the 20th stays on the line.
    @Test func chineseLinesEndAtClausesOrTwentyCharacters() {
        #expect(LyricLines.split("春天来了，河边的柳树发出新芽，孩子们在田野里奔跑，老人们坐在门口晒太阳。", width: Self.width)
            == ["春天来了，河边的柳树发出新芽，", "孩子们在田野里奔跑，老人们坐在门口晒太阳。"])
        let clause = String(repeating: "长", count: 34) + "。"
        #expect(LyricLines.split(clause, width: Self.width).map(\.count) == [20, 15])
    }

    /// The owner's rule: a word that crosses the width stays whole on its line, even when
    /// its end will not show; a word that starts past the width begins the next line.
    @Test func theWordThatCrossesTheWidthStaysWhole() {
        let short = "aaa bbb ccc ddd eee fff ggg hhh iii jjj "
        #expect(LyricLines.split(short + "abcdefghijklmno end.", width: Self.width) == [short + "abcdefghijklmno", "end."].map {
            $0.trimmingCharacters(in: .whitespaces)
        })
        let full = String(repeating: "aaa ", count: 11)
        #expect(LyricLines.split(full + "next", width: Self.width) == [full.trimmingCharacters(in: .whitespaces), "next"])
    }

    /// Latin text ends a line at a clause's end in its last fifth, else between words.
    @Test func latinLinesEndBetweenWords() {
        #expect(LyricLines.split("A boat moved slowly along the river, and the water carried the light.", width: Self.width)
            == ["A boat moved slowly along the river,", "and the water carried the light."])
        let text = "The morning was quiet, and a boat moved slowly along the river toward the far bank where the willows stood."
        let lines = LyricLines.split(text, width: Self.width)
        #expect(lines.joined(separator: " ") == text)
        #expect(lines.count == 3)
    }

    /// No line starts with punctuation or a closing quote.
    @Test func aClosingQuoteStaysWithItsClause() {
        let text = "他说：“我们明天一早就出发，去河边看看那些船。”她点了点头，没有再说什么，转身回屋里去了。"
        let lines = LyricLines.split(text, width: Self.width)
        #expect(lines.joined() == text)
        #expect(lines.allSatisfy { !"，。：”".contains($0.first!) })
    }
}
