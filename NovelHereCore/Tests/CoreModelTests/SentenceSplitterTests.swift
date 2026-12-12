import Testing
import CoreModel

@Suite struct SentenceSplitterTests {
    /// The sentences as strings, for readable expectations.
    private func split(_ text: String, max: Int = 150, min: Int = 8) -> [String] {
        SentenceSplitter(maxSentenceLength: max, minFragmentLength: min)
            .sentences(in: text)
            .map { String(text.substring(utf16Range: $0.range)!) }
    }

    /// An opening quote and the ellipsis after it open the next sentence, wherever it is.
    @Test func anOpeningQuoteAndEllipsisStayWithTheirSentence() {
        #expect(split("他愣住了，半天没有说话。“……你到底在说什么东西啊？”")
            == ["他愣住了，半天没有说话。", "“……你到底在说什么东西啊？”"])
        #expect(split("她看着窗外的雨，叹了一口气。“……”他没有回答，只是默默地点了点头。")
            == ["她看着窗外的雨，叹了一口气。", "“……”他没有回答，只是默默地点了点头。"])
        #expect(split("He paused for a while. …And then he left the room quietly.")
            == ["He paused for a while. ", "…And then he left the room quietly."])
    }

    /// Square, curly and CJK brackets close the sentence they end.
    @Test func closingBracketsStayWithTheirSentence() {
        #expect(split("Hello [world.] Next sentence starts here now.") == ["Hello [world.] ", "Next sentence starts here now."])
        #expect(split("他在信里这样写道［原文如此。］然后就走了出去再也没回来。")
            == ["他在信里这样写道［原文如此。］", "然后就走了出去再也没回来。"])
        #expect(split("他说〔这是真的。〕大家都不相信他说的那些话。") == ["他说〔这是真的。〕", "大家都不相信他说的那些话。"])
    }

    /// Nil if the structural guarantees hold, else a description of the first violation.
    private func violation(in text: String, splitter: SentenceSplitter) -> String? {
        let units = Array(text.utf16)
        func isLowSurrogate(_ offset: Int) -> Bool {
            offset < units.count && (0xDC00...0xDFFF).contains(units[offset])
        }
        var position = 0
        var paragraph = 0
        func skipNewlines() {
            while position < units.count && units[position] == 0x0A {
                position += 1
                paragraph += 1
            }
        }
        for sentence in splitter.sentences(in: text) {
            skipNewlines()
            let range = sentence.range
            if range.isEmpty { return "empty sentence at \(range)" }
            if range.lowerBound != position { return "gap or overlap: expected \(position), got \(range)" }
            if range.upperBound > units.count { return "out of bounds \(range)" }
            if units[range].contains(0x0A) { return "newline inside \(range)" }
            if sentence.paragraphIndex != paragraph { return "paragraph \(sentence.paragraphIndex) != \(paragraph) at \(range)" }
            if range.count > splitter.maxSentenceLength { return "too long \(range)" }
            if isLowSurrogate(range.lowerBound) || isLowSurrogate(range.upperBound) { return "splits a surrogate pair at \(range)" }
            position = range.upperBound
        }
        skipNewlines()
        return position == units.count ? nil : "text after \(position) is not covered"
    }

    // MARK: - Chinese

    @Test func breaksAfterChineseTerminators() {
        let text = "今天天气很好，我们一起出去玩吧。明天可能会下雨，记得带上雨伞！你真的已经准备好了吗？"
        #expect(split(text) == ["今天天气很好，我们一起出去玩吧。", "明天可能会下雨，记得带上雨伞！", "你真的已经准备好了吗？"])
    }

    @Test func keepsTerminatorRunsTogether() {
        let text = "他竟然这样说……真是让人难以置信？！我完全无法理解这件事。。。然后就没有然后了!?最后一句话在这里。"
        #expect(split(text) == [
            "他竟然这样说……", "真是让人难以置信？！", "我完全无法理解这件事。。。", "然后就没有然后了!?", "最后一句话在这里。",
        ])
    }

    @Test func absorbsClosingQuotesAndBrackets() {
        let text = "“你今天到底去了哪里？”小明疑惑地看着他问道。「我只是出去走了走。」（这其实是一句谎话！）『真的没有骗你。』【注：见第三章。】《完整的书名在这里？》最后他什么也没有说。"
        #expect(split(text) == [
            "“你今天到底去了哪里？”", "小明疑惑地看着他问道。", "「我只是出去走了走。」", "（这其实是一句谎话！）",
            "『真的没有骗你。』", "【注：见第三章。】", "《完整的书名在这里？》", "最后他什么也没有说。",
        ])
    }

    @Test func absorbsNestedClosers() {
        let text = "他回答说：“她告诉我‘明天一定会来的。’”然后大家就都安心地回家了。"
        #expect(split(text) == ["他回答说：“她告诉我‘明天一定会来的。’”", "然后大家就都安心地回家了。"])
    }

    @Test func shortAttributionJoinsTheQuoteBeforeIt() {
        let text = "“这真是太好了！”他说。然后他转身离开了这个房间。"
        #expect(split(text) == ["“这真是太好了！”他说。", "然后他转身离开了这个房间。"])
    }

    @Test func shortOpeningFragmentJoinsTheNextSentence() {
        #expect(split("“好。”他点了点头，表示同意这个计划。") == ["“好。”他点了点头，表示同意这个计划。"])
    }

    @Test func runsOfShortSentencesFormGroupsInsteadOfOneBlob() {
        #expect(split(String(repeating: "好。", count: 8)) == ["好。好。好。好。", "好。好。好。好。"])
        // A leftover short tail joins the group before it.
        #expect(split(String(repeating: "好。", count: 6)) == ["好。好。好。好。好。好。"])
        #expect(split(String(repeating: "好。", count: 100)).count == 25)
    }

    @Test func mergingNeverExceedsTheMaximum() {
        let text = "一二三四五六七八九十一二三四五六七八。好。"
        #expect(split(text, max: 20) == ["一二三四五六七八九十一二三四五六七八。", "好。"])
        #expect(split(text, max: 21) == [text])
    }

    @Test func minFragmentLengthZeroDisablesMerging() {
        #expect(split("好。行。走吧！", min: 0) == ["好。", "行。", "走吧！"])
    }

    // MARK: - Paragraphs and attachments

    @Test func neverCrossesParagraphsAndCountsParagraphIndices() {
        let text = "第一章\n这是第一段的内容。这是同一段的第二句话。\n\n最后一段。"
        let sentences = SentenceSplitter().sentences(in: text)
        #expect(sentences == [
            Sentence(range: 0..<3, paragraphIndex: 0),
            Sentence(range: 4..<13, paragraphIndex: 1),
            Sentence(range: 13..<24, paragraphIndex: 1),
            Sentence(range: 26..<31, paragraphIndex: 3),
        ])
    }

    @Test func emptyAndNewlineOnlyTextHaveNoSentences() {
        #expect(SentenceSplitter().sentences(in: "").isEmpty)
        #expect(SentenceSplitter().sentences(in: "\n\n\n").isEmpty)
    }

    @Test func attachmentPlaceholderIsNeutral() {
        let inline = "这是图片前面的一句话。\u{FFFC}这是图片后面的一句话。"
        #expect(split(inline) == ["这是图片前面的一句话。", "\u{FFFC}这是图片后面的一句话。"])

        let alone = "第一段的文字内容。\n\u{FFFC}\n第二段的文字内容。"
        let sentences = SentenceSplitter().sentences(in: alone)
        #expect(sentences.map(\.range) == [0..<9, 10..<11, 12..<21])
        #expect(sentences.map(\.paragraphIndex) == [0, 1, 2])
    }

    // MARK: - English and ASCII punctuation

    @Test func breaksEnglishSentencesAndKeepsTrailingSpace() {
        let text = "This is the first sentence. This is the second one! Is this the third? Yes, it surely is."
        #expect(split(text) == ["This is the first sentence. ", "This is the second one! ", "Is this the third? ", "Yes, it surely is."])
    }

    @Test func doesNotBreakInsideNumbersOrAbbreviations() {
        let text = "The value of pi is 3.14 and Mr. Smith knows it. He lives at example.com today. Dr. J. K. Rowling wrote e.g. many books in the U.S. Army library."
        #expect(split(text) == [
            "The value of pi is 3.14 and Mr. Smith knows it. ",
            "He lives at example.com today. ",
            "Dr. J. K. Rowling wrote e.g. many books in the U.S. Army library.",
        ])
        #expect(split("版本号是3.14.159，下载地址在后面。然后继续安装其他的软件。") == ["版本号是3.14.159，下载地址在后面。", "然后继续安装其他的软件。"])
    }

    @Test func asciiTerminatorGluedToAWordIsNotABreak() {
        let text = "Visit http://a.com/?q=1 for the details today. Thanks for reading all of this."
        #expect(split(text) == ["Visit http://a.com/?q=1 for the details today. ", "Thanks for reading all of this."])
        #expect(split("We waited...and waited for hours. Nothing happened at all.") == ["We waited...and waited for hours. ", "Nothing happened at all."])
    }

    @Test func asciiPunctuationInChineseTextStillBreaks() {
        #expect(split("你好吗我的朋友们!我是新来的同学.请大家多多关照?谢谢各位的帮助。") == ["你好吗我的朋友们!", "我是新来的同学.", "请大家多多关照?", "谢谢各位的帮助。"])
    }

    @Test func asciiQuotesCloseOnlyWhenOpen() {
        let english = #"He said "Stop right there!" and then walked away. "Why are you here?" she asked him."#
        #expect(split(english) == [#"He said "Stop right there!" and then walked away. "#, #""Why are you here?" she asked him."#])

        // The quote after 。 opens the next sentence; the one after 吧。 closes it.
        let chinese = #"他慢慢地站了起来说。"好的，我们现在就出发吧。"大家点了点头表示同意。"#
        #expect(split(chinese) == ["他慢慢地站了起来说。", #""好的，我们现在就出发吧。""#, "大家点了点头表示同意。"])
    }

    @Test func ellipsisCharacterEndsASentence() {
        #expect(split("I really do not know… Maybe we should ask her.") == ["I really do not know… ", "Maybe we should ask her."])
    }

    // MARK: - Long sentences

    @Test func splitsLongSentencesAtTheClauseMarkNearestTheMiddle() {
        let clause = "这是一个比较长的分句内容"            // 12 units
        let text = Array(repeating: clause, count: 14).joined(separator: "，") + "。"   // 182 units
        let parts = split(text)
        #expect(parts.count == 2)
        #expect(parts.map(\.utf16.count) == [91, 91])
        #expect(parts[0].hasSuffix("，"))
    }

    @Test func usesEveryKindOfClauseMark() {
        let text = "甲乙丙丁戊己庚辛壬癸、甲乙丙丁戊己庚辛壬癸：甲乙丙丁戊己庚辛壬癸；甲乙丙丁戊己庚辛壬癸，甲乙丙丁戊己庚辛壬癸。"
        #expect(split(text, max: 12) == ["甲乙丙丁戊己庚辛壬癸、", "甲乙丙丁戊己庚辛壬癸：", "甲乙丙丁戊己庚辛壬癸；", "甲乙丙丁戊己庚辛壬癸，", "甲乙丙丁戊己庚辛壬癸。"])
    }

    @Test func clauseMarkTakesItsClosingQuoteAlong() {
        let text = "“我们明天早上就一起出发，”他停了一下继续说道，“你们觉得怎么样。”"
        #expect(split(text, max: 14) == ["“我们明天早上就一起出发，”", "他停了一下继续说道，", "“你们觉得怎么样。”"])
        #expect(split(text, max: 24) == ["“我们明天早上就一起出发，”", "他停了一下继续说道，“你们觉得怎么样。”"])
    }

    @Test func asciiClauseMarksNeedAFollowingSpace() {
        let text = "The total was 1,000,000 units at 12:30, which surprised everyone in the room; nobody had expected it."
        let parts = split(text, max: 60)
        #expect(parts == ["The total was 1,000,000 units at 12:30, ", "which surprised everyone in the room; ", "nobody had expected it."])
    }

    @Test func fallsBackToSpacesThenToAHardCut() {
        let words = Array(repeating: "word", count: 40).joined(separator: " ")   // 199 units, no punctuation
        let parts = split(words)
        #expect(parts.count == 2)
        #expect(parts.allSatisfy { $0.utf16.count <= 150 })
        #expect(parts[0].hasSuffix("word ") && parts[1].hasPrefix("word"))

        let solid = String(repeating: "字", count: 1000)
        let cuts = split(solid)
        #expect(cuts.allSatisfy { $0.utf16.count <= 150 && $0.utf16.count >= 8 })
        #expect(cuts.joined() == solid)
    }

    @Test func hardCutsNeverSplitSurrogatePairsOrCombiningSequences() {
        let emoji = String(repeating: "😀", count: 401)   // 802 units
        for part in split(emoji) {
            #expect(part.utf16.count <= 150)
            #expect(part.utf16.count % 2 == 0)
            #expect(part.unicodeScalars.allSatisfy { $0.value == 0x1F600 })
        }
        #expect(violation(in: "a" + emoji, splitter: SentenceSplitter(maxSentenceLength: 3, minFragmentLength: 0)) == nil)

        // Family emoji joined by ZWJ (8 units each) with an odd prefix so the middle lands inside one.
        let family = "x" + String(repeating: "👨\u{200D}👩\u{200D}👧", count: 30)
        for part in split(family) {
            #expect(part.unicodeScalars.first?.value != 0x200D)
            #expect(part.unicodeScalars.last?.value != 0x200D)
        }
    }

    @Test func clampsDegenerateLimits() {
        let splitter = SentenceSplitter(maxSentenceLength: 0, minFragmentLength: 99)
        #expect(splitter.maxSentenceLength == 2)
        #expect(splitter.minFragmentLength == 1)
        #expect(violation(in: "这是一个很普通的句子。😀😀", splitter: splitter) == nil)
        #expect(SentenceSplitter().maxSentenceLength == 150)
        #expect(SentenceSplitter().minFragmentLength == 8)
    }

    // MARK: - Invariants

    @Test func coversRandomTextExactlyOnce() {
        var rng = SplitMix64(seed: 0x5E47E4CE)
        let alphabet = [
            "天", "地", "人", "你", "我", "他", "a", "b", "Z", "Mr", "3", "14", " ", " ", "\u{3000}",
            "。", "！", "？", "!", "?", "…", "……", ".", ". ", "...", "，", "、", "：", "；", ",", ", ", ";", ":",
            "”", "’", "」", "』", "）", "】", "》", ")", "\"", "'", "“", "「", "（",
            "\n", "\n", "\n\n", "😀", "👨\u{200D}👩\u{200D}👧", "e\u{301}", "\u{FFFC}", "❗\u{FE0F}", "𠮷",
        ]
        for round in 0..<1500 {
            let text = randomText(from: alphabet, maxPieces: round % 3 == 0 ? 400 : 80, using: &rng)
            let splitter = round % 2 == 0
                ? SentenceSplitter()
                : SentenceSplitter(maxSentenceLength: Int.random(in: 0...60, using: &rng),
                                   minFragmentLength: Int.random(in: 0...12, using: &rng))
            let problem = violation(in: text, splitter: splitter)
            #expect(problem == nil, "\(problem ?? "") max=\(splitter.maxSentenceLength) min=\(splitter.minFragmentLength) text=\(text.scalarValues)")
            if problem != nil { return }
        }
    }

    @Test func mergesEveryShortFragmentThatFits() {
        // After splitting, a short sentence may remain only if it is alone in its paragraph
        // or joining either neighbor would exceed the maximum.
        var rng = SplitMix64(seed: 0xF4A6)
        let alphabet = ["天", "地", "人", "和", "。", "！", "？", "，", "”", "\n", "a", " ", ". "]
        for _ in 0..<500 {
            let text = randomText(from: alphabet, maxPieces: 120, using: &rng)
            let splitter = SentenceSplitter(maxSentenceLength: 40, minFragmentLength: 8)
            let sentences = splitter.sentences(in: text)
            for (index, sentence) in sentences.enumerated() where sentence.range.count < 8 {
                let before = index > 0 && sentences[index - 1].paragraphIndex == sentence.paragraphIndex ? sentences[index - 1] : nil
                let after = index + 1 < sentences.count && sentences[index + 1].paragraphIndex == sentence.paragraphIndex ? sentences[index + 1] : nil
                for neighbor in [before, after].compactMap({ $0 }) {
                    #expect(neighbor.range.count + sentence.range.count > 40, "\(text.scalarValues) @\(sentence.range)")
                }
            }
        }
    }

    /// The sentence an offset belongs to: the one holding it; between sentences (a "\n") or
    /// past the last, the next or else the last.
    @Test func theSentenceAtAnOffset() {
        let sentences = [
            Sentence(range: 0..<4, paragraphIndex: 0), Sentence(range: 4..<9, paragraphIndex: 0),
            Sentence(range: 10..<14, paragraphIndex: 1),
        ]
        #expect([0, 3, 4, 8, 9, 10, 13, 14, 99].map { sentences.index(containing: $0) } == [0, 0, 1, 1, 2, 2, 2, 2, 2])
        #expect(sentences.lazy.map { $0 }.index(containing: 5) == 1)
        #expect([Sentence]().index(containing: 0) == nil)
    }

    /// Stored audio and positions are found again by sentence: the same text must always
    /// split the same way.
    @Test func isDeterministicAndPinned() {
        let text = "第一章 初见\n“你是谁？”林弦警惕地问道……对方没有回答，只是笑了笑。过了很久，他才开口：“我叫赵英珺，来自3.5公里外的研究所。”\n\u{FFFC}\nIt was 9 a.m. on a Monday. Nobody came."
        // 第一章 初见 | “你是谁？”林弦警惕地问道…… | 对方没有回答，只是笑了笑。 | 过了很久，…研究所。” | ￼ | It was 9 a.m. on a Monday.␠ | Nobody came.
        let expected: [Range<Int>] = [0..<6, 7..<22, 22..<35, 35..<66, 67..<68, 69..<96, 96..<108]
        let first = SentenceSplitter().sentences(in: text)
        #expect(first.map(\.range) == expected)
        #expect(first.map(\.paragraphIndex) == [0, 1, 1, 1, 2, 3, 3])
        #expect(SentenceSplitter().sentences(in: text) == first)
    }
}
