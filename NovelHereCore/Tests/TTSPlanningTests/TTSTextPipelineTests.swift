import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

/// Pins the frozen built-in rules. If one of these expectations has to change, stored audio of
/// existing users is invalidated: do not "fix" the expectation.
@Suite struct BuiltInRulePins {
    static let unchanged: [String] = [
        "你好，世界。",
        "“走吧。”他说。",
        "Chapter 1",
        "3.14",
        "第12章 风起",
        // Not junk: real sentences that merely resemble it.
        "本章完了吗？",
        "他向老板求推荐信。",
        "月票",
        "请访问www.apple.com了解详情。",
        "Visit https://example.com today.",
        "example.com",
        "ASP.NET",
        // Markers that label the text after them are kept.
        "方法：①先做；②再做。",
        "① 第一点",
        "[1] 注释内容",
        "a [1] b",
        "数组[1234]",
    ]

    static let rewritten: [(String, String)] = [
        ("  Hello   world.  ", "Hello world."),
        ("他说：\u{3000}“好。”", "他说： “好。”"),
        ("一\t二\u{00A0}\u{2003}三", "一 二 三"),
        // Attachment placeholder
        ("图\u{FFFC}片", "图片"),
        ("see \u{FFFC} here", "see here"),
        // Footnote markers
        ("鲁迅①曾说过。", "鲁迅曾说过。"),
        ("这句话有出处[1]。", "这句话有出处。"),
        ("这句话有出处。①", "这句话有出处。"),
        ("这句话有出处。 [3]", "这句话有出处。"),
        ("见下文〔3〕，另见［１２］。", "见下文，另见。"),
        ("word[1][2] next", "word next"),
        ("参见[注2]。", "参见。"),
        ("第㉑条㊿", "第条"),
    ]

    static let skipped: [String] = [
        // Punctuation, whitespace, symbols
        "", "   ", "。。。", "……", "——", "***", "＊＊＊", "★☆★", "—— · ——", "😀", "\u{FFFC}", "“……”", "$%&",
        // Lone markers
        "①", "[12]", "①②③",
        // Bare URLs
        "https://www.example.com/book/1.html", "www.xxx.com", "（www.biquge.com）", "HTTP://EXAMPLE.COM",
        "http://example.com/a?b=1&c=2#top。",
        // Site ads
        "www.xxx.com 最快更新",
        "天才一秒记住本站地址：www.biquge.com。",
        "手机用户请浏览m.xxx.com阅读，更新最快。",
        "笔趣阁 biquge.com",
        "最新章节请到 https://m.example.cc/ 阅读",
        // End-of-chapter markers
        "本章完", "（本章完）", "(本章完)", "【本章完】", "未完待续", "未完待续……", "本章结束。", "（本章未完，待续）",
        // Promo lines
        "求月票", "求月票！", "求推荐票、求收藏、求订阅！", "PS：新书期，跪求收藏和推荐票！", "求订阅求打赏，谢谢大家",
    ]

    @Test(arguments: unchanged)
    func leavesAlone(_ text: String) {
        #expect(TTSTextPipeline.builtInTTSText(for: text).unicodeScalars.elementsEqual(text.unicodeScalars))
    }

    @Test(arguments: rewritten)
    func rewrites(_ input: String, _ expected: String) {
        #expect(TTSTextPipeline.builtInTTSText(for: input).unicodeScalars.elementsEqual(expected.unicodeScalars))
    }

    @Test(arguments: skipped)
    func skips(_ text: String) {
        #expect(TTSTextPipeline.builtInTTSText(for: text) == "")
    }

    @Test func versionIsOne() {
        #expect(TTSTextPipeline.builtInRulesVersion == 1)
    }

    @Test func pipelineWithoutUserRulesIsTheBuiltInRules() {
        let pipeline = TTSTextPipeline()
        for text in Self.unchanged + Self.skipped + Self.rewritten.map(\.0) {
            #expect(pipeline.ttsText(for: text) == TTSTextPipeline.builtInTTSText(for: text))
        }
    }

    @Test func outputIsAFixedPoint() {
        for text in Self.unchanged + Self.rewritten.map(\.1) {
            #expect(TTSTextPipeline.builtInTTSText(for: text) == text)
        }
    }

    /// Reference values from `printf '%s' … | shasum -a 256`, first 32 hex digits.
    @Test func hashIsTruncatedSHA256OfUTF8() {
        let pipeline = TTSTextPipeline()
        #expect(pipeline.hash(of: "你好，世界。").hex == "6ac5565122a5e33aa2289d893a24f2aa")
        #expect(pipeline.hash(of: "Hello world.").hex == "aa3ec16e6acc809d8b2818662276256a")
        #expect(pipeline.hash(of: "").hex == "e3b0c44298fc1c149afbf4c8996fb924")
        #expect(pipeline.hash(of: "你好，世界。") == SentenceHash(ttsText: "你好，世界。"))
        #expect(pipeline.hash(of: "你好，世界。") != pipeline.hash(of: "你好,世界。"))
    }
}

@Suite struct SentenceHashTests {
    @Test func codableAsPlainString() throws {
        let hash = SentenceHash(ttsText: "你好")
        let data = try JSONEncoder().encode([hash])
        #expect(String(decoding: data, as: UTF8.self) == "[\"\(hash.hex)\"]")
        #expect(try JSONDecoder().decode([SentenceHash].self, from: data) == [hash])
    }

    @Test func rejectsMalformedHex() {
        #expect(SentenceHash(hex: "abc") == nil)
        #expect(SentenceHash(hex: String(repeating: "G", count: 32)) == nil)
        #expect(SentenceHash(hex: String(repeating: "A", count: 32)) == nil)
        #expect(SentenceHash(hex: String(repeating: "a", count: 32)) != nil)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode([SentenceHash].self, from: Data("[\"xyz\"]".utf8))
        }
    }
}

@Suite struct ReplacementRuleTests {
    @Test func literalRule() {
        let pipeline = TTSTextPipeline(rules: [ReplacementRule(pattern: "长安", replacement: "常安")])
        #expect(pipeline.ttsText(for: "他去了长安，长安很大。") == "他去了常安，常安很大。")
    }

    @Test func literalRuleIsNotARegex() {
        let pipeline = TTSTextPipeline(rules: [ReplacementRule(pattern: "a.c", replacement: "X")])
        #expect(pipeline.ttsText(for: "abc a.c") == "abc X")
    }

    @Test func regexRuleWithCaptureGroup() {
        let rule = ReplacementRule(pattern: "第(\\d+)章", replacement: "第$1回", isRegex: true)
        #expect(TTSTextPipeline(rules: [rule]).ttsText(for: "第12章 风起") == "第12回 风起")
    }

    @Test func rulesApplyInOrder() {
        let first = ReplacementRule(pattern: "甲", replacement: "乙")
        let second = ReplacementRule(pattern: "乙", replacement: "丙")
        #expect(TTSTextPipeline(rules: [first, second]).ttsText(for: "甲乙") == "丙丙")
        #expect(TTSTextPipeline(rules: [second, first]).ttsText(for: "甲乙") == "乙丙")
    }

    @Test func disabledAndForeignBookRulesAreIgnored() {
        let disabled = ReplacementRule(pattern: "甲", replacement: "X", isEnabled: false)
        let otherBook = ReplacementRule(pattern: "乙", replacement: "Y", bookID: "b2")
        let thisBook = ReplacementRule(pattern: "丙", replacement: "Z", bookID: "b1")
        let global = ReplacementRule(pattern: "丁", replacement: "W")
        let rules = [disabled, otherBook, thisBook, global]
        #expect(TTSTextPipeline(rules: rules, bookID: "b1").ttsText(for: "甲乙丙丁") == "甲乙ZW")
        #expect(TTSTextPipeline(rules: rules).ttsText(for: "甲乙丙丁") == "甲乙丙W")
    }

    @Test func scopesAreSeparate() {
        let spoken = ReplacementRule(pattern: "重", replacement: "虫", scope: .ttsOnly)
        let shown = ReplacementRule(pattern: "的", replacement: "地", scope: .displayAndTTS)
        let pipeline = TTSTextPipeline(rules: [spoken, shown])
        #expect(pipeline.ttsText(for: "重的") == "虫的")
        #expect(pipeline.displayText(for: "重的\n重的") == "重地\n重地")
    }

    @Test func invalidRulesAreIgnoredAndReported() {
        let broken = ReplacementRule(pattern: "(", replacement: "x", isRegex: true)
        let empty = ReplacementRule(pattern: "", replacement: "x")
        #expect(TTSTextPipeline(rules: [broken, empty]).ttsText(for: "你(好") == "你(好")
        #expect(throws: ReplacementRule.ValidationError.invalidRegex) { try broken.validate() }
        #expect(throws: ReplacementRule.ValidationError.emptyPattern) { try empty.validate() }
        #expect(throws: Never.self) { try ReplacementRule(pattern: "(", replacement: "x").validate() }
    }

    @Test func ruleThatLeavesNothingToSaySkipsTheSentence() {
        let pipeline = TTSTextPipeline(rules: [ReplacementRule(pattern: "[\\p{Han}]+", replacement: "", isRegex: true)])
        #expect(pipeline.ttsText(for: "“你好。”") == "")
    }

    @Test func rulesCannotReviveASkippedSentence() {
        let pipeline = TTSTextPipeline(rules: [ReplacementRule(pattern: "本章完", replacement: "这一章结束了")])
        #expect(pipeline.ttsText(for: "（本章完）") == "")
    }

    @Test func whitespaceIsCollapsedAfterRules() {
        let pipeline = TTSTextPipeline(rules: [ReplacementRule(pattern: "，", replacement: "  ")])
        #expect(pipeline.ttsText(for: "甲，乙，") == "甲 乙")
    }

    @Test func codableRoundTrip() throws {
        let rule = ReplacementRule(
            pattern: "a+", replacement: "b", isRegex: true, scope: .displayAndTTS, isEnabled: false, bookID: "b1"
        )
        let decoded = try JSONDecoder().decode(ReplacementRule.self, from: JSONEncoder().encode(rule))
        #expect(decoded == rule)
    }
}

@Suite struct PrepareTests {
    @Test func prepareMatchesSentenceBySentence() {
        let text = "第一句话在这里。第二句话也在这里！\n（本章完）\nHello there, world. Next sentence here."
        let pipeline = TTSTextPipeline()
        let sentences = SentenceSplitter().sentences(in: text)
        let prepared = pipeline.prepare(sentences, in: text)
        #expect(prepared.count == sentences.count)
        for (sentence, item) in zip(sentences, prepared) {
            let display = String(text.substring(utf16Range: sentence.range)!)
            #expect(item.sentence == sentence)
            #expect(item.ttsText == pipeline.ttsText(for: display))
            #expect(item.isSkipped == item.ttsText.isEmpty)
            #expect(item.hash == (item.isSkipped ? nil : pipeline.hash(of: item.ttsText)))
            #expect(item.characterCount == item.ttsText.count)
        }
        #expect(prepared.map(\.isSkipped) == [false, false, true, false, false])
        #expect(prepared[3].ttsText == "Hello there, world.")
    }

    @Test func withoutAMapASentenceIsStoredWhereItIsShown() {
        let text = "第一句话在这里。第二句话也在这里！\n（本章完）"
        let sentences = SentenceSplitter().sentences(in: text)
        let pipeline = TTSTextPipeline()
        for prepared in [
            pipeline.prepare(sentences, in: text),
            pipeline.prepare(sentences, in: text, offsets: .identity(length: text.utf16.count)),
        ] {
            #expect(prepared.map(\.storedRange) == sentences.map(\.range))
        }
        let sentence = TTSSentence(sentence: Sentence(range: 3..<9, paragraphIndex: 0), ttsText: "甲")
        #expect(sentence.storedRange == 3..<9)
    }

    /// Decision 121: each sentence of the shown text knows its stretch of the stored text.
    @Test func sentencesCarryTheirStoredRanges() throws {
        let stored = "张三慢慢地走进了那间屋子。李四跟着他也走了进来。\n求月票！求推荐票！\n王五在门外站了很久很久。"
        let rules = [
            ReplacementRule(pattern: "张三", replacement: "张三丰", scope: .displayAndTTS),
            ReplacementRule(pattern: "^求月票.*$", replacement: "", isRegex: true, scope: .displayAndTTS),
            ReplacementRule(pattern: "王五", replacement: "老王", scope: .ttsOnly),
        ]
        let (chapter, sentences) = shownSentences(for: stored, rules: rules)
        let shown = chapter.content.text
        #expect(shown == "张三丰慢慢地走进了那间屋子。李四跟着他也走了进来。\n王五在门外站了很久很久。")
        #expect(sentences.map { shown.substring(utf16Range: $0.sentence.range).map(String.init) } == [
            "张三丰慢慢地走进了那间屋子。", "李四跟着他也走了进来。", "王五在门外站了很久很久。",
        ])
        // The stored text of each: the first with the name as stored, the others unchanged.
        #expect(sentences.map { stored.substring(utf16Range: $0.storedRange).map(String.init) } == [
            "张三慢慢地走进了那间屋子。", "李四跟着他也走了进来。", "王五在门外站了很久很久。",
        ])
        // The text rule is in the TTS text because it is in the shown text; the
        // pronunciation is applied on top, and moves nothing.
        #expect(sentences.map(\.ttsText) == ["张三丰慢慢地走进了那间屋子。", "李四跟着他也走了进来。", "老王在门外站了很久很久。"])
        #expect(sentences[2].sentence.paragraphIndex == 1)

        // A sentence made skipped keeps both ranges.
        let skipped = sentences[2].skipped()
        #expect(skipped.isSkipped && skipped.hash == nil && skipped.characterCount == 0)
        #expect(skipped.sentence == sentences[2].sentence && skipped.storedRange == sentences[2].storedRange)
        #expect(skipped.storedRange != skipped.sentence.range)
    }

    /// Sentences written by one replacement all stand for the stretch it replaced; a
    /// sentence around a replacement covers it whole. Stored ranges are never empty and
    /// keep the order of the sentences at both bounds.
    @Test func sentencesInsideOneReplacementShareItsStoredRange() {
        let stored = "序言就写在这里了。甲\n后面还有一段正文。"
        let rule = ReplacementRule(pattern: "甲", replacement: "他来了又走了，走了又回来。他又回来了，回来了又走了。", scope: .displayAndTTS)
        let (chapter, sentences) = shownSentences(for: stored, rules: [rule])
        #expect(chapter.offsets.edits.map(\.stored) == [9..<10])
        #expect(sentences.map(\.storedRange) == [0..<9, 9..<10, 9..<10, 11..<20])
        // A deletion at the very start and end of the chapter belongs to no sentence.
        let trimmed = shownSentences(for: "广告\n正文就写在这里了。\n广告", rules: [
            ReplacementRule(pattern: "广告", replacement: "", scope: .displayAndTTS),
        ])
        #expect(trimmed.chapter.content.text == "正文就写在这里了。")
        #expect(trimmed.sentences.map(\.storedRange) == [3..<12])
    }
}
