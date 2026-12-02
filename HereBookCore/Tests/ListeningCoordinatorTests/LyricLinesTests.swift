import Testing
@testable import ListeningCoordinator

/// A long sentence cut into lyric lines (decision 75): about 20 Chinese characters or 44
/// Latin ones to a line, each line filled, nothing lost.
@Suite struct LyricLinesTests {
    @Test func aShortSentenceIsOneLine() {
        #expect(LyricLines.split("第0章的第0句，写一点文字。") == ["第0章的第0句，写一点文字。"])
        #expect(LyricLines.split("Short one.") == ["Short one."])
    }

    /// Chinese: 20 characters to a line, at a clause's end when one leaves the line well
    /// filled; punctuation after the 20th stays on the line.
    @Test func chineseLinesEndAtClausesOrTwentyCharacters() {
        #expect(LyricLines.split("春天来了，河边的柳树发出新芽，孩子们在田野里奔跑，老人们坐在门口晒太阳。")
            == ["春天来了，河边的柳树发出新芽，", "孩子们在田野里奔跑，老人们坐在门口晒太阳。"])
        let clause = String(repeating: "长", count: 34) + "。"
        #expect(LyricLines.split(clause).map(\.count) == [20, 15])
    }

    /// The owner's rule: a word that crosses the width stays whole on its line, even when
    /// its end will not show; a word that starts past the width begins the next line.
    @Test func theWordThatCrossesTheWidthStaysWhole() {
        let short = "aaa bbb ccc ddd eee fff ggg hhh iii jjj "
        #expect(LyricLines.split(short + "abcdefghijklmno end.") == [short + "abcdefghijklmno", "end."].map {
            $0.trimmingCharacters(in: .whitespaces)
        })
        let full = String(repeating: "aaa ", count: 11)
        #expect(LyricLines.split(full + "next") == [full.trimmingCharacters(in: .whitespaces), "next"])
    }

    /// Latin text ends a line at a clause's end in its last fifth, else between words.
    @Test func latinLinesEndBetweenWords() {
        #expect(LyricLines.split("A boat moved slowly along the river, and the water carried the light.")
            == ["A boat moved slowly along the river,", "and the water carried the light."])
        let text = "The morning was quiet, and a boat moved slowly along the river toward the far bank where the willows stood."
        let lines = LyricLines.split(text)
        #expect(lines.joined(separator: " ") == text)
        #expect(lines.count == 3)
    }

    /// No line starts with punctuation or a closing quote.
    @Test func aClosingQuoteStaysWithItsClause() {
        let text = "他说：“我们明天一早就出发，去河边看看那些船。”她点了点头，没有再说什么，转身回屋里去了。"
        let lines = LyricLines.split(text)
        #expect(lines.joined() == text)
        #expect(lines.allSatisfy { !"，。：”".contains($0.first!) })
    }
}
