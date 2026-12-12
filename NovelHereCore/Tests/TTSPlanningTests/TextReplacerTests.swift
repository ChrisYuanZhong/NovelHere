import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

/// Decision 121: a book's text replacements applied to a stored chapter, and the map back.
@Suite struct TextReplacerTests {
    private let picture = "\u{FFFC}"

    private func rule(_ pattern: String, _ replacement: String, regex: Bool = false) -> ReplacementRule {
        ReplacementRule(pattern: pattern, replacement: replacement, isRegex: regex, scope: .displayAndTTS, bookID: "book")
    }

    private func shown(_ stored: ChapterContent, _ rules: [ReplacementRule]) -> ShownChapter {
        let result = TextReplacer(rules: rules, bookID: "book").apply(to: stored)
        #expect(result.stalled.isEmpty)
        return result.chapter
    }

    private func shown(_ text: String, _ rules: [ReplacementRule]) -> ShownChapter {
        shown(ChapterContent(title: "章", text: text), rules)
    }

    private func edit(_ stored: Range<Int>, _ shown: Range<Int>) -> OffsetMap.Edit {
        OffsetMap.Edit(stored: stored, shown: shown)
    }

    private func offset(of part: String, in text: String) -> Int {
        (text as NSString).range(of: part).location
    }

    // MARK: - Matching

    @Test func literalAndRegexRulesReplaceInOrder() {
        let chapter = shown("张三走了。\n李四来了。", [rule("张三", "张三丰"), rule("(李)四", "$1大四", regex: true)])
        #expect(chapter.content.text == "张三丰走了。\n李大四来了。")
        #expect(chapter.content.title == "章")
        // Only what changed is an edit: 三 -> 三丰, and 李 -> 李大 (what a match keeps is not).
        #expect(chapter.offsets.edits == [edit(1..<2, 1..<3), edit(6..<7, 7..<9)])
        #expect(chapter.offsets.storedLength == 11 && chapter.offsets.shownLength == 13)

        // Each rule works on what the one before it left.
        #expect(shown("甲乙", [rule("甲", "乙"), rule("乙", "丙")]).content.text == "丙丙")
        #expect(shown("甲乙", [rule("乙", "丙"), rule("甲", "乙")]).content.text == "乙丙")
        // A literal pattern is literal, and case-sensitive.
        #expect(shown("a.c abc A.C", [rule("a.c", "x")]).content.text == "x abc A.C")
    }

    /// The owner's case: a block of several lines taken out by one regex.
    @Test func aMatchMayCrossParagraphs() {
        let stored = "第一段。\n【广告开始】\n买书请到某站。\n【广告结束】\n第二段。"
        let second = offset(of: "第二段。", in: stored)
        let withBreak = shown(stored, [rule("【广告开始】[\\s\\S]*?【广告结束】\\n?", "", regex: true)])
        #expect(withBreak.content.text == "第一段。\n第二段。")
        #expect(withBreak.offsets.edits == [edit(5..<second, 5..<5)])
        // Without the line break in the pattern, the paragraph it leaves empty goes too.
        let withoutBreak = shown(stored, [rule("【广告开始】[\\s\\S]*?【广告结束】", "", regex: true)])
        #expect(withoutBreak.content.text == "第一段。\n第二段。")
        #expect(withoutBreak.offsets.edits == [edit(5..<second - 1, 5..<5), edit(second - 1..<second, 5..<5)])
        // A place in the block is the start of the paragraph after it.
        #expect(withoutBreak.offsets.shown(fromStored: 12) == 5)
        #expect(withoutBreak.offsets.stored(fromShown: 5) == second)

        // A literal pattern may hold a line break as well; here it joins two paragraphs.
        #expect(shown("甲。\n乙。", [rule("。\n乙", "，乙")]).content.text == "甲，乙。")
    }

    @Test func anchorsMatchEachLineAndADotStaysInItsLine() {
        let stored = "甲乙\n丙丁\n甲丁"
        #expect(shown(stored, [rule("^甲", "子", regex: true)]).content.text == "子乙\n丙丁\n子丁")
        #expect(shown(stored, [rule("丁$", "", regex: true)]).content.text == "甲乙\n丙\n甲")
        let unchanged = shown(stored, [rule("乙.丙", "X", regex: true)])
        #expect(unchanged.content.text == stored)
        #expect(unchanged.offsets.isIdentity)
        #expect(shown(stored, [rule("(?s)乙.丙", "X", regex: true)]).content.text == "甲X丁\n甲丁")
    }

    @Test func zeroLengthMatchesAreSkipped() {
        // `x*` matches the empty text at every place; only the match with text counts.
        #expect(shown("axxb", [rule("x*", "-", regex: true)]).content.text == "a-b")
        // A pattern that matches no text inserts nothing.
        let stored = ChapterContent(title: "章", text: "甲乙\n丙")
        for pattern in ["^", "$", "(?=乙)", "x*"] {
            let result = shown(stored, [rule(pattern, "> ", regex: true)])
            #expect(result.content == stored)
            #expect(result.offsets.isIdentity)
        }
    }

    @Test func noMatchReturnsTheStoredContent() {
        let stored = ChapterContent(
            title: "章", text: "标题\n甲\u{FFFC}乙",
            styleRuns: [.init(range: 0..<2, kind: .heading(level: 1))],
            attachments: [.init(utf16Offset: 4, resourceName: "a.png")], isFrontMatter: true)
        let replacer = TextReplacer(rules: [rule("丙", "丁"), rule("^戊+$", "", regex: true)], bookID: "book")
        let result = replacer.apply(to: stored)
        #expect(result.chapter == ShownChapter(stored: stored))
        #expect(result.chapter.offsets == .identity(length: 6))
        #expect(result.stalled.isEmpty)
        // A match replaced by its own text is no change either.
        #expect(shown(stored, [rule("甲", "甲"), rule("(乙)", "$1", regex: true)]) == ShownChapter(stored: stored))
        // An empty chapter stays empty.
        let empty = ChapterContent(title: "章", text: "")
        #expect(shown(empty, [rule("甲", "乙"), rule(".*", "x", regex: true)]) == ShownChapter(stored: empty))
    }

    @Test func onlyTheBooksEnabledTextRulesApply() {
        let disabled = ReplacementRule(pattern: "甲", replacement: "X", scope: .displayAndTTS, isEnabled: false, bookID: "book")
        let otherBook = ReplacementRule(pattern: "乙", replacement: "Y", scope: .displayAndTTS, bookID: "other")
        let spoken = ReplacementRule(pattern: "丙", replacement: "Z", scope: .ttsOnly, bookID: "book")
        let broken = ReplacementRule(pattern: "(", replacement: "x", isRegex: true, scope: .displayAndTTS, bookID: "book")
        let empty = ReplacementRule(pattern: "", replacement: "x", scope: .displayAndTTS, bookID: "book")
        let own = rule("丁", "W")
        let global = ReplacementRule(pattern: "戊", replacement: "V", scope: .displayAndTTS)
        let rules = [disabled, otherBook, spoken, broken, empty, own, global]

        let replacer = TextReplacer(rules: rules, bookID: "book")
        #expect(replacer.ruleIDs == [own.id, global.id])
        #expect(!replacer.isEmpty)
        let stored = ChapterContent(title: "章", text: "甲乙丙丁戊(")
        #expect(replacer.apply(to: stored).chapter.content.text == "甲乙丙WV(")
        // Rules the library leaves out for this book.
        #expect(replacer.apply(to: stored, skipping: [own.id]).chapter.content.text == "甲乙丙丁V(")
        #expect(replacer.apply(to: stored, skipping: [own.id, global.id]).chapter == ShownChapter(stored: stored))
        // No book: the global rules alone.
        #expect(TextReplacer(rules: rules, bookID: nil).ruleIDs == [global.id])
        #expect(TextReplacer(rules: [disabled, otherBook, spoken, broken, empty], bookID: "book").isEmpty)
        // The pipeline's text-only view goes through the same replacer.
        #expect(TTSTextPipeline(rules: rules, bookID: "book").displayText(for: stored.text) == "甲乙丙WV(")
    }

    // MARK: - Blank paragraphs

    @Test func anEmptiedParagraphGoesWithItsNewline() {
        let chapter = shown("一。\n求月票！\n二。", [rule("求月票！", "")])
        #expect(chapter.content.text == "一。\n二。")
        // The match, then the line break after the paragraph it emptied.
        #expect(chapter.offsets.edits == [edit(3..<7, 3..<3), edit(7..<8, 3..<3)])
        #expect(chapter.offsets.shown(fromStored: 5) == 3)
        #expect(chapter.offsets.stored(fromShown: 3) == 8)
        // Several in a row, and at the start.
        #expect(shown("广告\n广告\n一。\n广告\n广告\n二。", [rule("^广告$", "", regex: true)]).content.text == "一。\n二。")
    }

    /// attack-correctness 1: the edits of emptied paragraphs at the end of a chapter do not
    /// overlap.
    @Test func theLastParagraphEmptiedTakesTheNewlineBefore() {
        let chapter = shown("一。\n二。\n（完）", [rule("（完）", "")])
        #expect(chapter.content.text == "一。\n二。")
        #expect(chapter.offsets.edits == [edit(5..<6, 5..<5), edit(6..<9, 5..<5)])

        let two = shown("一。\n（完）\n（完）", [rule("（完）", "")])
        #expect(two.content.text == "一。")
        #expect(two.offsets.edits == [edit(2..<7, 2..<2), edit(7..<10, 2..<2)])
        #expect(two.offsets.stored(fromShown: 0..<2) == 0..<2)

        let only = shown("（完）", [rule("（完）", "")])
        #expect(only.content.text == "")
        #expect(only.offsets.edits == [edit(0..<3, 0..<0)])
    }

    /// attack-correctness 10: what is left of a paragraph is only spaces.
    @Test func aParagraphLeftWithOnlySpacesGoes() {
        #expect(shown("甲 乙\n丙", [rule("甲", ""), rule("乙", "")]).content.text == "丙")
        #expect(shown("丙\n甲 乙", [rule("[甲乙]", "\u{3000}", regex: true)]).content.text == "丙")
        #expect(shown("甲\n乙\n丙", [rule("乙", " ")]).content.text == "甲\n丙")
    }

    // MARK: - Spaces left by edits (ENG-3)

    /// A block taken out from between two words leaves one space, not two, and none at a
    /// paragraph's start or end.
    @Test func deletingBetweenWordsLeavesOneSpace() {
        let stored = "Hello AD world. AD starts here.\nends with AD"
        let deleted = shown(stored, [rule("AD", "")])
        #expect(deleted.content.text == "Hello world. starts here.\nends with")
        checkInvariants(stored: ChapterContent(title: "章", text: stored), shown: deleted)
        // The first space stays where it was; the second goes with the deletion.
        #expect(deleted.offsets.edits.first == edit(6..<8, 6..<6))
        #expect(deleted.offsets.shown(fromStored: 0..<5) == 0..<5)
        #expect(deleted.offsets.shown(fromStored: 9) == 6)
        #expect(deleted.offsets.stored(fromShown: 6) == 9)

        #expect(shown("甲 乙 丙", [rule("乙", "")]).content.text == "甲 丙")
        #expect(shown("AD first\nlast AD", [rule("AD", "")]).content.text == "first\nlast")
        #expect(shown("一。\n甲 乙。\n二。", [rule("甲", ""), rule("。$", "", regex: true)]).content.text == "一\n乙\n二")
    }

    /// The lead's decision: a replacement of spaces is written as typed, and the run it
    /// makes with the spaces around it becomes one space.
    @Test func aReplacementOfSpacesIsWrittenAndRunsBecomeOneSpace() {
        let stored = "Hello AD world. AD starts here.\nends with AD"
        #expect(shown(stored, [rule("AD", " ")]).content.text == "Hello world. starts here.\nends with")
        #expect(shown(stored, [rule("AD", "   ")]).content.text == "Hello world. starts here.\nends with")
        // Between characters that had no space, the space typed is there.
        #expect(shown("你好广告世界。", [rule("广告", " ")]).content.text == "你好 世界。")
        #expect(shown("你好广告世界。", [rule("广告", "  ")]).content.text == "你好 世界。")
        #expect(shown("你好广告世界。", [rule("广告", "")]).content.text == "你好世界。")
        // At a paragraph's start or end it leaves nothing.
        #expect(shown("甲乙", [rule("甲", " ")]).content.text == "乙")
        #expect(shown("甲乙\n丙", [rule("乙", "\u{3000}")]).content.text == "甲\n丙")
        // The first space of a run is the one that stays, whatever kind it is.
        #expect(shown("甲\u{3000}乙 丙", [rule("乙", "")]).content.text == "甲\u{3000}丙")
        // A replacement that writes a line break: no space is left on either side of it.
        #expect(shown("甲 乙 丙", [rule("乙", "\n")]).content.text == "甲\n丙")
    }

    /// Text no rule touched is never altered: a stored text that is not in the normalizer's
    /// form keeps its own spacing away from the edits, and right beside them.
    @Test func spacesNoRuleMadeStay() {
        let stored = " A  B  C AD D \n E  \nF  ADG  H"
        let chapter = shown(stored, [rule("AD", "")])
        #expect(chapter.content.text == " A  B  C D \n E  \nF  G  H")
        // A run beside an edit that writes text is as the stored text had it.
        #expect(shown("A  BX  C", [rule("B", "Q")]).content.text == "A  QX  C")
        #expect(shown("甲 \n 乙丙", [rule("乙", "丁")]).content.text == "甲 \n 丁丙")
        #expect(shown(" 甲乙 ", [rule("甲", "子"), rule("乙", "丑")]).content.text == " 子丑 ")
        // But one the edit brought to the paragraph's edge goes, and a run it joined is one.
        #expect(shown("A  BX  C", [rule("BX", "")]).content.text == "A C")
        #expect(shown("甲  乙\n丙  丁", [rule("乙", ""), rule("丙", "")]).content.text == "甲\n丁")
    }

    @Test func aChapterEmptiedByRulesIsEmpty() {
        let stored = ChapterContent(
            title: "章", text: "标题\n甲\u{FFFC}乙",
            styleRuns: [.init(range: 0..<2, kind: .heading(level: 1)), .init(range: 3..<6, kind: .emphasis)],
            attachments: [.init(utf16Offset: 4, resourceName: "a.png")])
        let whole = shown(stored, [rule("[\\s\\S]+", "", regex: true)])
        #expect(whole.content == ChapterContent(title: "章", text: ""))
        #expect(whole.offsets.edits == [edit(0..<6, 0..<0)])
        // Line by line: the lines, then the line break left between them.
        let lines = shown(stored, [rule(".+", "", regex: true)])
        #expect(lines.content == ChapterContent(title: "章", text: ""))
        #expect(lines.offsets.shownLength == 0 && lines.offsets.storedLength == 6)
        #expect(lines.offsets.edits.map(\.stored) == [0..<2, 2..<3, 3..<6])
    }

    // MARK: - What a rule writes

    @Test func replacementsAreNFCWithoutLineSeparatorsButANewlineStays() {
        // Decomposed é becomes one unit, as in the stored text.
        let composed = shown("甲", [rule("甲", "e\u{301}")])
        #expect(Array(composed.content.text.utf16) == [0xE9])
        // Line separators other than "\n" are not text.
        #expect(Array(shown("甲", [rule("甲", "x\r\ny\u{2028}z\u{0B}w\u{2029}\u{85}\u{0C}")]).content.text.utf16)
            == Array("x\nyzw".utf16))
        // A line break a capture brings back still separates paragraphs.
        #expect(shown("甲\n乙", [rule("(甲)(\\n)(乙)", "$3$2$1", regex: true)]).content.text == "乙\n甲")
        // A literal pattern is compared in NFC too.
        #expect(shown("caf\u{E9}", [rule("cafe\u{301}", "茶")]).content.text == "茶")
    }

    @Test func aPictureInsideAMatchGoesWithIt() {
        // 图0 ￼1 后2 \n3 甲4 ￼5 乙6
        let stored = ChapterContent(
            title: "章", text: "图\(picture)后\n甲\(picture)乙",
            attachments: [.init(utf16Offset: 1, resourceName: "a.png", altText: "一"), .init(utf16Offset: 5, resourceName: "b.png")])
        let dropped = shown(stored, [rule("甲.乙", "丙", regex: true)])
        #expect(dropped.content.text == "图\(picture)后\n丙")
        #expect(dropped.content.attachments == [.init(utf16Offset: 1, resourceName: "a.png", altText: "一")])

        // Pictures outside every match move with their text.
        let moved = shown(stored, [rule("图", "图片"), rule("甲", "")])
        #expect(moved.content.text == "图片\(picture)后\n\(picture)乙")
        #expect(moved.content.attachments.map(\.utf16Offset) == [2, 5])
        #expect(moved.content.attachments.map(\.resourceName) == ["a.png", "b.png"])

        // A picture cannot be written, only kept: not by a replacement, not through a capture.
        let written = shown(stored, [rule("后", "\(picture)尾")])
        #expect(written.content.text == "图\(picture)尾\n甲\(picture)乙")
        #expect(written.content.attachments.map(\.utf16Offset) == [1, 5])
        let captured = shown(stored, [rule("(.)后", "$1$1", regex: true)])
        #expect(captured.content.text == "图\n甲\(picture)乙")
        #expect(captured.content.attachments == [.init(utf16Offset: 3, resourceName: "b.png")])

        // A paragraph that is only a picture is not blank.
        let alone = ChapterContent(title: "章", text: "甲\n\(picture)\n乙", attachments: [.init(utf16Offset: 2, resourceName: "a.png")])
        #expect(shown(alone, [rule("甲", "")]).content.text == "\(picture)\n乙")
    }

    // MARK: - Edits

    @Test func aLaterRuleInsideAnEarlierReplacementWidensTheEdit() {
        // 乙丙 -> XYZ, then Z丁 -> W: the second match takes the first replacement in whole.
        let widened = shown("甲乙丙丁戊", [rule("乙丙", "XYZ"), rule("Z丁", "W")])
        #expect(widened.content.text == "甲XYW戊")
        #expect(widened.offsets.edits == [edit(1..<4, 1..<4)])
        // A match wholly inside the replacement changes its length only.
        let inside = shown("甲乙丙丁戊", [rule("乙丙", "XYZ"), rule("Y", "")])
        #expect(inside.content.text == "甲XZ丁戊")
        #expect(inside.offsets.edits == [edit(1..<3, 1..<3)])
        // A match over two replacements and the text between them.
        let over = shown("甲乙丙丁戊", [rule("乙", "子丑"), rule("丁", "寅卯"), rule("丑丙寅", "-")])
        #expect(over.content.text == "甲子-卯戊")
        #expect(over.offsets.edits == [edit(1..<4, 1..<4)])
        // A match over a deletion takes it too.
        let deletion = shown("甲乙丙丁戊", [rule("丙", ""), rule("乙丁", "X")])
        #expect(deletion.content.text == "甲X戊")
        #expect(deletion.offsets.edits == [edit(1..<4, 1..<2)])
    }

    @Test func severalMatchesInsideOneEarlierReplacementMakeOneEdit() {
        let chapter = shown("甲乙丙", [rule("乙", "XYXYX"), rule("Y", "-")])
        #expect(chapter.content.text == "甲X-X-X丙")
        #expect(chapter.offsets.edits == [edit(1..<2, 1..<6)])
        // The last of them reaches into the text after the replacement.
        let reaching = shown("甲乙丙丁", [rule("乙", "XYXY"), rule("X|Y丙", "-", regex: true)])
        #expect(reaching.content.text == "甲-Y--丁")
        #expect(reaching.offsets.edits == [edit(1..<3, 1..<5)])
        // A match that starts where the replacement ends is an edit of its own.
        let after = shown("甲乙丙丁", [rule("乙", "XYXY"), rule("Y(?=X)|丙", "-", regex: true)])
        #expect(after.content.text == "甲X-XY-丁")
        #expect(after.offsets.edits == [edit(1..<2, 1..<5), edit(2..<3, 5..<6)])
    }

    /// attack-correctness 6: a place in the third of three replacements in a row is not thrown
    /// back to the first.
    @Test func adjacentEditsAreNotMerged() {
        let chapter = shown("甲甲甲乙", [rule("甲", "子丑")])
        #expect(chapter.content.text == "子丑子丑子丑乙")
        #expect(chapter.offsets.edits == [edit(0..<1, 0..<2), edit(1..<2, 2..<4), edit(2..<3, 4..<6)])
        #expect(chapter.offsets.stored(fromShown: 4) == 2)
        #expect(chapter.offsets.shown(fromStored: 2) == 4)
        // Nor does a later rule beside an earlier replacement join it.
        let beside = shown("甲乙丙", [rule("甲", "子"), rule("乙", "丑")])
        #expect(beside.offsets.edits == [edit(0..<1, 0..<1), edit(1..<2, 1..<2)])
    }

    // MARK: - The smallest edits (ENG-1)

    private func sentences(of chapter: ShownChapter) -> [TTSSentence] {
        TTSTextPipeline().prepare(
            SentenceSplitter().sentences(in: chapter.content.text), in: chapter.content.text, offsets: chapter.offsets)
    }

    /// Each sentence's stored range ends where the next one's begins, or before.
    private func areDisjointAndOrdered(_ sentences: [TTSSentence]) -> Bool {
        sentences.allSatisfy { !$0.storedRange.isEmpty }
            && zip(sentences, sentences.dropFirst()).allSatisfy { $0.storedRange.upperBound <= $1.storedRange.lowerBound }
    }

    /// The finding's first rule: a quotation converted by a regex that keeps the speech. Only
    /// the two marks are edits, so the sentences of the speech keep their own stored ranges.
    @Test func aCaptureTheTemplateWritesBackIsKept() {
        let stored = "他说：「你好。我走了。明天见。」然后他离开了。第二天来了。"
        let chapter = shown(stored, [rule("「([^」]*)」", "“$1”", regex: true)])
        #expect(chapter.content.text == "他说：“你好。我走了。明天见。”然后他离开了。第二天来了。")
        #expect(chapter.offsets.edits == [edit(3..<4, 3..<4), edit(15..<16, 15..<16)])
        checkInvariants(stored: ChapterContent(title: "章", text: stored), shown: chapter)

        let sentences = sentences(of: chapter)
        #expect(sentences.count >= 2)
        #expect(areDisjointAndOrdered(sentences))
        for sentence in sentences {
            // The text is as long as it was: every sentence is where it is shown, both ways.
            #expect(sentence.storedRange == sentence.sentence.range)
            #expect(chapter.offsets.shown(fromStored: sentence.storedRange) == sentence.sentence.range)
        }
        // A place inside the speech is that place, not the start of the quotation.
        for offset in 4..<15 {
            #expect(chapter.offsets.shown(fromStored: offset) == offset)
            #expect(chapter.offsets.stored(fromShown: offset) == offset)
        }

        // The same in English, where the text gets longer: (…) -> [[…]].
        let english = "He left (it was late. Nobody saw him. Nobody cared) and went home. The end."
        let bracketed = shown(english, [rule("\\(([^)]*)\\)", "[[$1]]", regex: true)])
        #expect(bracketed.content.text == "He left [[it was late. Nobody saw him. Nobody cared]] and went home. The end.")
        #expect(bracketed.offsets.edits == [edit(8..<9, 8..<10), edit(50..<51, 51..<53)])
        let spoken = self.sentences(of: bracketed)
        #expect(spoken.count == 4)
        #expect(areDisjointAndOrdered(spoken))
        #expect(spoken.map(\.storedRange) == SentenceSplitter().sentences(in: english).map(\.range))

        // A quotation of many paragraphs (`[^」]` crosses lines): still two edits of one mark.
        let long = "「" + Array(repeating: "一句话。又一句话。", count: 40).joined(separator: "\n") + "」"
        let pages = shown(long, [rule("「([^」]*)」", "“$1”", regex: true)])
        #expect(pages.offsets.edits == [edit(0..<1, 0..<1), edit(long.utf16.count - 1..<long.utf16.count, long.utf16.count - 1..<long.utf16.count)])
        #expect(areDisjointAndOrdered(self.sentences(of: pages)))
        #expect(Set((0..<long.utf16.count).map { pages.offsets.stored(fromShown: $0) }).count == long.utf16.count)
    }

    /// The finding's second rule: one paragraph per sentence. The line break written between
    /// two kept captures takes the character before it into its edit, so each sentence still
    /// ends where it ended and the next starts at its own first character.
    @Test func aLineBreakPutBetweenSentencesLeavesTheirStoredRangesExact() {
        let stored = "第一句话说完了。第二句话也说完了！第三句话还在说吗？第四句话结束。"
        let chapter = shown(stored, [rule("([。！？])([^」\\n])", "$1\n$2", regex: true)])
        #expect(chapter.content.text == "第一句话说完了。\n第二句话也说完了！\n第三句话还在说吗？\n第四句话结束。")
        #expect(chapter.offsets.edits == [edit(7..<8, 7..<9), edit(16..<17, 17..<19), edit(25..<26, 27..<29)])
        checkInvariants(stored: ChapterContent(title: "章", text: stored), shown: chapter)

        let sentences = sentences(of: chapter)
        #expect(sentences.map(\.storedRange) == [0..<8, 8..<17, 17..<26, 26..<33])
        #expect(areDisjointAndOrdered(sentences))
        for sentence in sentences {
            // A sentence's stored start is shown at its start; its end takes the line break.
            #expect(chapter.offsets.shown(fromStored: sentence.storedRange.lowerBound) == sentence.sentence.range.lowerBound)
            let back = chapter.offsets.shown(fromStored: sentence.storedRange)
            #expect(back.lowerBound == sentence.sentence.range.lowerBound)
            #expect(back.upperBound - sentence.sentence.range.upperBound <= 1)
        }
    }

    @Test func whatAMatchKeepsIsNotAnEdit() {
        // What the replacement begins and ends with in common with the match is kept.
        #expect(shown("甲乙丙丁", [rule("乙丙", "乙X丙")]).offsets.edits == [edit(1..<2, 1..<3)])
        #expect(shown("甲乙丙丁", [rule("乙丙", "乙")]).offsets.edits == [edit(2..<3, 2..<2)])
        #expect(shown("甲乙丙丁", [rule("乙丙", "丙")]).offsets.edits == [edit(1..<2, 1..<1)])
        #expect(shown("甲乙丙丁", [rule("乙丙", "乙戊己丙")]).offsets.edits == [edit(1..<2, 1..<4)])
        #expect(shown("甲乙丙丁", [rule("乙丙", "X乙丙")]).offsets.edits == [edit(1..<2, 1..<3)])
        #expect(shown("甲乙丙丁", [rule("乙丙", "乙丙X")]).offsets.edits == [edit(2..<3, 2..<4)])
        #expect(shown("甲乙乙丁", [rule("乙乙", "乙")]).offsets.edits == [edit(2..<3, 2..<2)])
        // Not half of a surrogate pair: 😀 and 😁 share their first unit.
        let faces = shown("甲😀丁", [rule("😀", "😁")])
        #expect(faces.content.text == "甲😁丁")
        #expect(faces.offsets.edits == [edit(1..<3, 1..<3)])
        #expect(shown("甲😀丁", [rule("甲😀", "甲😀😀")]).offsets.edits == [edit(1..<3, 1..<5)])

        // An insertion whose text ends with an opening mark goes with what follows it.
        let opened = shown("他说你好。", [rule("(说)(你)", "$1：“$2", regex: true)])
        #expect(opened.content.text == "他说：“你好。")
        #expect(opened.offsets.edits == [edit(2..<3, 2..<5)])
        // Insertions on both sides of a single kept character join into one edit.
        let wrapped = shown("甲乙丙", [rule("(乙)", "「$1」", regex: true)])
        #expect(wrapped.content.text == "甲「乙」丙")
        #expect(wrapped.offsets.edits == [edit(1..<2, 1..<4)])
        // The whole match written back around new text: `$0` is kept too.
        #expect(shown("甲，乙", [rule("[，。]", "$0 ", regex: true)]).offsets.edits == [edit(1..<2, 1..<3)])

        // Captures out of order: the first one the template writes in its place is kept, the
        // other is written anew.
        let swapped = shown("甲乙丙丁戊", [rule("(乙丙)(丁)", "$2$1", regex: true)])
        #expect(swapped.content.text == "甲丁乙丙戊")
        #expect(swapped.offsets.edits == [edit(1..<3, 1..<1), edit(3..<4, 1..<4)])
        // A capture outside the match (a lookbehind's) is written, not kept.
        let behind = shown("甲乙丙", [rule("(?<=(甲))乙", "$1$1", regex: true)])
        #expect(behind.content.text == "甲甲甲丙")
        #expect(behind.offsets.edits == [edit(1..<2, 1..<3)])
        // A capture that took part in no match, a group that does not exist, an escaped `$`.
        let odd = shown("甲乙丙", [rule("(乙)(丁)?", "<$2$1\\$1$7$10>", regex: true)])
        #expect(odd.content.text == "甲<乙$1乙0>丙")
        checkInvariants(stored: ChapterContent(title: "章", text: "甲乙丙"), shown: odd)
        // Text that composes with the capture beside it: the match is replaced whole, and the
        // text is still what the regex writes.
        let composed = shown("甲e乙", [rule("(e)", "$1\u{301}", regex: true)])
        #expect(Array(composed.content.text.utf16) == Array("甲\u{E9}乙".utf16))
        #expect(composed.offsets.edits == [edit(1..<2, 1..<2)])
    }

    @Test func aStyleRunOverKeptTextStays() {
        // 「0 强1 调2 的3 话4 」5 完6
        let stored = ChapterContent(
            title: "章", text: "「强调的话」完",
            styleRuns: [.init(range: 1..<3, kind: .emphasis), .init(range: 0..<6, kind: .strong), .init(range: 5..<6, kind: .underline)])
        let chapter = shown(stored, [rule("「([^」]*)」", "“$1”", regex: true)])
        #expect(chapter.content.text == "“强调的话”完")
        #expect(chapter.content.styleRuns == stored.styleRuns)
        checkInvariants(stored: stored, shown: chapter)
    }

    /// `CompiledRule.minimal` by itself: every change it returns has a range, and they write
    /// the same text.
    @Test func theSmallestChangesWriteTheSameText() {
        typealias Match = CompiledRule.Match
        let units = Array("甲乙丙丁".utf16)
        func text(_ string: String) -> [UInt16] { Array(string.utf16) }
        func minimal(_ changes: [Match]) -> [Match]? { CompiledRule.minimal(changes, within: 0..<4, of: units) }
        // Nothing to do, nothing changed.
        #expect(minimal([Match(range: 0..<4, replacement: units)]) == [])
        #expect(minimal([Match(range: 1..<1, replacement: [])]) == [])
        // An insertion takes the character before it; at the start of the match, the one after.
        #expect(minimal([Match(range: 2..<2, replacement: text("X"))]) == [Match(range: 1..<2, replacement: text("乙X"))])
        #expect(minimal([Match(range: 0..<0, replacement: text("X"))]) == [Match(range: 0..<1, replacement: text("X甲"))])
        #expect(minimal([Match(range: 4..<4, replacement: text("X"))]) == [Match(range: 3..<4, replacement: text("丁X"))])
        #expect(minimal([Match(range: 2..<2, replacement: text("X（"))]) == [Match(range: 2..<3, replacement: text("X（丙"))])
        // Two insertions with one character between them: the second joins the first.
        #expect(
            CompiledRule.minimal(
                [Match(range: 0..<0, replacement: text("X")), Match(range: 1..<1, replacement: text("Y"))], within: 0..<1, of: units)
                == [Match(range: 0..<1, replacement: text("X甲Y"))])
        // With room after it, the second takes the next character instead.
        #expect(
            minimal([Match(range: 0..<0, replacement: text("X")), Match(range: 1..<1, replacement: text("Y"))])
                == [Match(range: 0..<1, replacement: text("X甲")), Match(range: 1..<2, replacement: text("Y乙"))])
        // An insertion right after a change keeps clear of it.
        #expect(
            minimal([Match(range: 0..<2, replacement: text("子")), Match(range: 2..<2, replacement: text("X"))])
                == [Match(range: 0..<2, replacement: text("子")), Match(range: 2..<3, replacement: text("X丙"))])
        // No room at all: a match of no text.
        #expect(CompiledRule.minimal([Match(range: 2..<2, replacement: text("X"))], within: 2..<2, of: units) == nil)
        // Whole pairs are taken, never half of one.
        let pair = Array("😀😀".utf16)
        #expect(
            CompiledRule.minimal([Match(range: 2..<2, replacement: text("X"))], within: 0..<4, of: pair)
                == [Match(range: 0..<2, replacement: text("😀X"))])
        #expect(
            CompiledRule.minimal([Match(range: 0..<0, replacement: text("X"))], within: 0..<4, of: pair)
                == [Match(range: 0..<2, replacement: text("X😀"))])
        #expect(CompiledRule.templatePieces("a$1\\$2$12b", groups: 1) == [.text(text("a")), .group(1), .text(text("$2")), .group(1), .text(text("2b"))])
        #expect(CompiledRule.templatePieces("$12$0", groups: 12) == [.group(12), .group(0)])
    }

    // MARK: - Style runs

    @Test func styleRunsFollowTheirTextAndEmptyOnesGo() {
        // 标0 题1 \n2 甲3 乙4 丙5 丁6
        let stored = ChapterContent(
            title: "章", text: "标题\n甲乙丙丁",
            styleRuns: [
                .init(range: 0..<2, kind: .heading(level: 2)),
                .init(range: 3..<5, kind: .emphasis),
                .init(range: 5..<7, kind: .strong),
                .init(range: 4..<5, kind: .superscript),
                .init(range: 3..<7, kind: .noIndent),
            ])
        let chapter = shown(stored, [rule("乙丙", "X")])
        #expect(chapter.content.text == "标题\n甲X丁")
        #expect(chapter.content.styleRuns == [
            .init(range: 0..<2, kind: .heading(level: 2)),
            // Ends inside the match: ends before the replacement.
            .init(range: 3..<4, kind: .emphasis),
            // Starts inside the match: starts with the replacement, where the other ended.
            .init(range: 4..<6, kind: .strong),
            // The run wholly inside the match is gone.
            .init(range: 3..<6, kind: .noIndent),
        ])
        // A run over text that grows, and runs after it.
        let longer = shown(stored, [rule("标题", "大标题")])
        #expect(longer.content.styleRuns.map(\.range) == [0..<3, 4..<6, 6..<8, 5..<6, 4..<8])
    }

    @Test func aDeletedHeadingDoesNotStyleTheNextParagraph() {
        let stored = ChapterContent(
            title: "章", text: "第一章\n正文。", styleRuns: [.init(range: 0..<3, kind: .heading(level: 1))])
        let chapter = shown(stored, [rule("^第.章$", "", regex: true)])
        #expect(chapter.content.text == "正文。")
        #expect(chapter.content.styleRuns == [])

        let last = ChapterContent(
            title: "章", text: "正文。\n（完）", styleRuns: [.init(range: 4..<7, kind: .alignment(.center))])
        let trimmed = shown(last, [rule("（完）", "")])
        #expect(trimmed.content.text == "正文。")
        #expect(trimmed.content.styleRuns == [])
    }

    // MARK: - Time

    /// A pattern with nested repetition takes time exponential in the run of "a" before it
    /// fails; the budget ends it, the rule is reported, and the other rules still apply.
    @Test(.timeLimit(.minutes(1))) func aRunawayRegexStopsWithinItsBudget() {
        let slow = rule("(a+)+$", "x", regex: true)
        let fine = rule("!", "?")
        let stored = ChapterContent(title: "章", text: String(repeating: "a", count: 60) + "!\n第二段。")
        let clock = ContinuousClock()
        var result = (chapter: ShownChapter(stored: stored), stalled: Set<UUID>())
        let elapsed = clock.measure {
            result = TextReplacer(rules: [slow, fine], bookID: "book").apply(to: stored, budget: .milliseconds(100))
        }
        #expect(result.stalled == [slow.id])
        #expect(result.chapter.content.text == String(repeating: "a", count: 60) + "?\n第二段。")
        #expect(elapsed < .seconds(5))
        print("decision 121: a runaway regex with a 100 ms budget was stopped after \(elapsed)")

        // Alone, the chapter is served as stored.
        let alone = TextReplacer(rules: [slow], bookID: "book").apply(to: stored, budget: .milliseconds(50))
        #expect(alone.stalled == [slow.id])
        #expect(alone.chapter == ShownChapter(stored: stored))
        // The editor's count gives up in the same way.
        #expect(TextReplacer.matchCount(of: slow, in: stored.text, budget: .milliseconds(50)) == nil)
        // A rule that finishes in time is not reported.
        let quick = TextReplacer(rules: [fine], bookID: "book").apply(to: stored, budget: .seconds(2))
        #expect(quick.stalled.isEmpty)
    }

    /// The budget is the rule's own running time (decision 121): time that passes while the
    /// thread does not run (the app suspended, the thread kept waiting for a core) is not
    /// the rule's, and a rule that takes microseconds is not found too slow for it.
    @Test func timeTheThreadDoesNotRunCostsARuleNothing() throws {
        let fast = try #require(CompiledRule(rule("甲", "x", regex: true)))
        let units = Array("甲乙甲乙甲".utf16)
        var found: [Range<Int>] = []
        // The thread stands still for three budgets after the first match, as a suspended
        // process does in the middle of a chapter.
        let end = fast.forEachMatch(in: units, limit: MatchingLimit(budget: .milliseconds(100))) { range, _ in
            if found.isEmpty { Thread.sleep(forTimeInterval: 0.3) }
            found.append(range)
        }
        #expect(end == .finished)
        #expect(found == [0..<1, 2..<3, 4..<5])

        // The same from the clocks' side: a minute went by on the wall before the first
        // question and the thread ran for none of it, so nothing of two seconds is spent;
        // and a budget of nothing is spent at once.
        var waited = MatchingBudget(.seconds(2), waiting: .seconds(60))
        let spentByWaiting = [waited.isSpent(), waited.isSpent()]
        #expect(spentByWaiting == [false, false])
        var none = MatchingBudget(.zero)
        let spentAtOnce = none.isSpent()
        #expect(spentAtOnce)
    }

    /// A budget is spent by running: the thread works for longer than it allows.
    @Test func aBudgetIsSpentByRunning() {
        var budget = MatchingBudget(.milliseconds(20))
        let clock = ContinuousClock()
        let start = clock.now
        var spins = 0
        var isSpent = budget.isSpent()
        #expect(!isSpent)
        while !isSpent, clock.now - start < .seconds(30) {
            spins += 1
            isSpent = budget.isSpent()
        }
        #expect(isSpent)
        #expect(clock.now - start >= .milliseconds(20))
        #expect(spins > 0)
    }

    /// The editor's count is given up with its task (decision 121): matching stops at the
    /// next match or progress report, not at the end of the text or of the budget. A
    /// chapter made for everyone (`apply`) is never given up.
    @Test func matchingStopsWhenItsTaskIsCanceledOnlyWhereAsked() async throws {
        let fast = try #require(CompiledRule(rule("甲", "x", regex: true)))
        let units = Array("甲乙甲乙甲".utf16)
        let ends = await Task { () -> (asked: MatchingEnd, askedCalls: Int, other: MatchingEnd, otherCalls: Int) in
            var askedCalls = 0
            // Canceled in the middle of the enumeration, at the first match.
            let asked = fast.forEachMatch(in: units, limit: MatchingLimit(budget: nil, stopsWhenCancelled: true)) { _, _ in
                askedCalls += 1
                withUnsafeCurrentTask { $0?.cancel() }
            }
            var otherCalls = 0
            let other = fast.forEachMatch(in: units, limit: MatchingLimit(budget: nil)) { _, _ in otherCalls += 1 }
            return (asked, askedCalls, other, otherCalls)
        }.value
        #expect(ends.asked == .cancelled)
        #expect(ends.askedCalls == 1)
        #expect(ends.other == .finished)
        #expect(ends.otherCalls == 3)

        let stored = ChapterContent(title: "章", text: "甲乙甲乙甲")
        let rules = [rule("乙", "丙"), rule("甲", "x", regex: true)]
        let counted = rule("x", "", regex: true)
        let canceled = Task { () -> (applied: Bool, counted: Bool, text: String, count: Int?) in
            withUnsafeCurrentTask { $0?.cancel() }
            let replacer = TextReplacer(rules: rules, bookID: "book")
            let applied = (try? replacer.applyUnlessCancelled(to: stored)) != nil
            let count = (try? TextReplacer.matchCountUnlessCancelled(of: counted, in: "x丙x")) != nil
            return (applied, count, replacer.apply(to: stored).chapter.content.text, TextReplacer.matchCount(of: counted, in: "x丙x"))
        }
        let result = await canceled.value
        #expect(!result.applied)
        #expect(!result.counted)
        #expect(result.text == "x丙x丙x")
        #expect(result.count == 2)
        // Not canceled, the two are `apply` and `matchCount`.
        #expect(try TextReplacer(rules: rules, bookID: "book").applyUnlessCancelled(to: stored).chapter.content.text == "x丙x丙x")
        #expect(try TextReplacer.matchCountUnlessCancelled(of: counted, in: "x丙x") == 2)
    }

    @Test func matchesAreCountedAsTheyAreReplaced() {
        let text = "甲乙\n甲丙\n丁甲"
        #expect(TextReplacer.matchCount(of: rule("甲", "x"), in: text) == 3)
        #expect(TextReplacer.matchCount(of: rule("^甲", "x", regex: true), in: text) == 2)
        #expect(TextReplacer.matchCount(of: rule("甲[\\s\\S]*甲", "x", regex: true), in: text) == 1)
        #expect(TextReplacer.matchCount(of: rule("戊", "x"), in: text) == 0)
        // Matches of no text are not matches.
        #expect(TextReplacer.matchCount(of: rule("x*", "-", regex: true), in: text) == 0)
        #expect(TextReplacer.matchCount(of: rule("^", "-", regex: true), in: text) == 0)
        // A rule that fails validation matches nothing; a disabled one is still counted.
        #expect(TextReplacer.matchCount(of: rule("(", "x", regex: true), in: text) == 0)
        #expect(TextReplacer.matchCount(of: rule("", "x"), in: text) == 0)
        var disabled = rule("甲", "x")
        disabled.isEnabled = false
        #expect(TextReplacer.matchCount(of: disabled, in: text) == 3)
        // A pronunciation rule keeps its own options: `^` is the start of the text.
        let spoken = ReplacementRule(pattern: "^甲", replacement: "x", isRegex: true, scope: .ttsOnly)
        #expect(TextReplacer.matchCount(of: spoken, in: text) == 1)
        #expect(TextReplacer.matchCount(of: rule("甲", "x"), in: "") == 0)
    }

    /// 5 regex rules and 5 literal rules over a chapter of 100,000 UTF-16 units of Chinese
    /// text. The library allows each regex rule 2 s per chapter.
    @Test func tenRulesOverALongChapterTakeLittleTime() {
        var rng = SplitMix64(seed: 118)
        var text = ""
        while text.utf16.count < 100_000 {
            text += (text.isEmpty ? "" : "\n") + randomChapterText(paragraphs: 200, using: &rng)
        }
        let stored = ChapterContent(title: "章", text: text)
        let rules = [
            rule("^.*求月票.*$", "", regex: true),
            rule("[（(]本章完[)）]", "", regex: true),
            rule("www\\.[a-z.]+ ?最快更新", "", regex: true),
            rule("天地(玄黄)?", "乾坤$1", regex: true),
            rule("(?:…){3,}", "……", regex: true),
            rule("宇宙", "世界"),
            rule("日月", "昼夜"),
            rule("寒来暑往", "四季"),
            rule("＊＊＊", ""),
            rule("秋收冬藏", "收藏好了"),
        ]
        let replacer = TextReplacer(rules: rules, bookID: "book")
        let clock = ContinuousClock()
        var result = (chapter: ShownChapter(stored: stored), stalled: Set<UUID>())
        let elapsed = clock.measure { result = replacer.apply(to: stored, budget: .seconds(2)) }
        #expect(result.stalled.isEmpty)
        #expect(!result.chapter.offsets.isIdentity)
        #expect(!result.chapter.content.text.contains("求月票"))
        #expect(!result.chapter.content.text.contains("本章完"))
        checkInvariants(stored: stored, shown: result.chapter)
        let counted = clock.measure {
            for rule in rules { _ = TextReplacer.matchCount(of: rule, in: text, budget: .seconds(2)) }
        }
        print(
            "decision 121: 5 regex + 5 literal rules over \(text.utf16.count) units: \(elapsed) "
                + "(\(result.chapter.offsets.edits.count) edits, \(result.chapter.content.text.utf16.count) units shown); "
                + "counting the matches of all ten: \(counted)")
        #expect(elapsed < .seconds(10))

        // Rules that match at nearly every character, with and without a kept capture: the
        // smallest edits are found per match, so this is where they would cost.
        for (pattern, template) in [("\\S", "x"), ("(.)", "$1"), ("(.)(.)", "$2$1"), ("([。！？])([^」\\n])", "$1\n$2"), ("「([^」]*)」", "“$1”")] {
            let dense = TextReplacer(rules: [rule(pattern, template, regex: true)], bookID: "book")
            var edits = 0
            let taken = clock.measure { edits = dense.apply(to: stored, budget: nil).chapter.offsets.edits.count }
            print("decision 121: \(pattern) -> \(template.debugDescription) over \(text.utf16.count) units: \(taken) (\(edits) edits)")
            #expect(taken < .seconds(10))
        }
    }

    // MARK: - Against an oracle

    /// What holds between any stored chapter and its shown chapter.
    private func checkInvariants(
        stored: ChapterContent, shown: ShownChapter, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let storedUnits = Array(stored.text.utf16)
        let shownUnits = Array(shown.content.text.utf16)
        let map = shown.offsets
        #expect(map.storedLength == storedUnits.count, sourceLocation: sourceLocation)
        #expect(map.shownLength == shownUnits.count, sourceLocation: sourceLocation)
        if map.isIdentity { #expect(shown.content == stored, sourceLocation: sourceLocation) }

        // Edits: non-empty stored stretches, in order, disjoint; the text between them is the
        // same on both sides.
        var storedEnd = 0
        var shownEnd = 0
        var insideStored = [Bool](repeating: false, count: storedUnits.count)
        var insideShown = [Bool](repeating: false, count: shownUnits.count)
        var editsHold = true
        for edit in map.edits {
            editsHold = editsHold && !edit.stored.isEmpty && edit.stored.lowerBound >= storedEnd
                && edit.stored.upperBound <= storedUnits.count && edit.shown.upperBound <= shownUnits.count
                && edit.shown.lowerBound - shownEnd == edit.stored.lowerBound - storedEnd
            guard editsHold else { break }
            for index in edit.stored { insideStored[index] = true }
            for index in edit.shown { insideShown[index] = true }
            storedEnd = edit.stored.upperBound
            shownEnd = edit.shown.upperBound
        }
        #expect(editsHold, sourceLocation: sourceLocation)
        guard editsHold else { return }
        #expect(shownUnits.count - shownEnd == storedUnits.count - storedEnd, sourceLocation: sourceLocation)

        // Kept text is the same text, found through the map in both directions.
        #expect(
            storedUnits.indices.allSatisfy { insideStored[$0] || storedUnits[$0] == shownUnits[map.shown(fromStored: $0)] },
            sourceLocation: sourceLocation)
        #expect(
            shownUnits.indices.allSatisfy { insideShown[$0] || shownUnits[$0] == storedUnits[map.stored(fromShown: $0)] },
            sourceLocation: sourceLocation)

        // A place in kept text is the same place again after a round trip, from either side.
        #expect(
            storedUnits.indices.allSatisfy { insideStored[$0] || map.stored(fromShown: map.shown(fromStored: $0)) == $0 },
            sourceLocation: sourceLocation)
        #expect(
            shownUnits.indices.allSatisfy { insideShown[$0] || map.shown(fromStored: map.stored(fromShown: $0)) == $0 },
            sourceLocation: sourceLocation)

        // Where the stored text has no space at a paragraph's start or end and no run of
        // spaces, the shown text has none either.
        func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x3000 || unit == 0xA0 }
        func strayed(_ units: [UInt16]) -> Bool {
            units.indices.contains { index in
                guard isSpace(units[index]) else { return false }
                return index == 0 || units[index - 1] == 0x0A || isSpace(units[index - 1])
                    || index + 1 == units.count || units[index + 1] == 0x0A
            }
        }
        if !strayed(storedUnits) { #expect(!strayed(shownUnits), sourceLocation: sourceLocation) }

        // The form of the stored text: no blank paragraph, so no line break at either end.
        if !shownUnits.isEmpty {
            let paragraphs = shownUnits.split(separator: 0x0A, omittingEmptySubsequences: false)
            #expect(
                paragraphs.allSatisfy { paragraph in paragraph.contains { $0 != 0x20 && $0 != 0x3000 } },
                sourceLocation: sourceLocation)
        }

        // Pictures: each kept one is at its placeholder, and every placeholder has its picture.
        #expect(
            shown.content.attachments.allSatisfy { shownUnits.indices.contains($0.utf16Offset) && shownUnits[$0.utf16Offset] == 0xFFFC },
            sourceLocation: sourceLocation)
        #expect(
            shown.content.attachments.map(\.utf16Offset) == shownUnits.indices.filter { shownUnits[$0] == 0xFFFC },
            sourceLocation: sourceLocation)

        // Style runs: non-empty, inside the text, in the stored order.
        #expect(
            shown.content.styleRuns.allSatisfy { !$0.range.isEmpty && $0.range.upperBound <= shownUnits.count },
            sourceLocation: sourceLocation)
        let expectedRuns = stored.styleRuns.compactMap { run -> ChapterContent.StyleRun? in
            let range = map.shown(fromStored: run.range.lowerBound)..<map.shown(fromStored: run.range.upperBound)
            return range.isEmpty ? nil : ChapterContent.StyleRun(range: range, kind: run.kind)
        }
        #expect(shown.content.styleRuns == expectedRuns, sourceLocation: sourceLocation)

        // Every sentence of the shown text has stored text, in order at both bounds.
        let sentences = TTSTextPipeline().prepare(
            SentenceSplitter().sentences(in: shown.content.text), in: shown.content.text, offsets: map)
        #expect(sentences.allSatisfy { !$0.storedRange.isEmpty }, sourceLocation: sourceLocation)
        #expect(
            zip(sentences, sentences.dropFirst()).allSatisfy {
                $0.storedRange.lowerBound <= $1.storedRange.lowerBound && $0.storedRange.upperBound <= $1.storedRange.upperBound
            },
            sourceLocation: sourceLocation)
    }

    /// The shown text and pictures, by the plainest means: Foundation's own replacing, rule
    /// after rule over the whole text, then the blank paragraphs dropped. It knows nothing of
    /// segments or maps. Each picture is given a private-use character of its own, so that it
    /// can be told apart at the end; the generated rules name neither that range nor U+FFFC.
    private func oracle(_ stored: ChapterContent, _ rules: [ReplacementRule]) -> (text: String, attachments: [ChapterContent.Attachment]) {
        func isMark(_ scalar: Unicode.Scalar) -> Bool { (0xE000..<0xF000).contains(scalar.value) }
        func withoutMarks(_ text: String) -> String {
            String(String.UnicodeScalarView(text.unicodeScalars.filter { !isMark($0) }))
        }
        var pictures = 0
        var text = String(String.UnicodeScalarView(stored.text.unicodeScalars.map { scalar -> Unicode.Scalar in
            guard scalar.value == 0xFFFC else { return scalar }
            pictures += 1
            return Unicode.Scalar(UInt32(0xE000 + pictures - 1))!
        }))
        for rule in rules {
            if rule.isRegex {
                guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: [.anchorsMatchLines]) else { continue }
                let source = text as NSString
                var result = ""
                var end = 0
                for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) where match.range.length > 0 {
                    result += source.substring(with: NSRange(location: end, length: match.range.location - end))
                    result += withoutMarks(regex.replacementString(for: match, in: text, offset: 0, template: rule.replacement))
                    end = NSMaxRange(match.range)
                }
                text = result + source.substring(from: end)
            } else {
                text = text.replacingOccurrences(of: rule.pattern, with: rule.replacement, options: .literal)
            }
        }
        // The stored text has no space at a paragraph's start or end and no run of spaces,
        // so every such space in what the rules left is their doing.
        text = text.components(separatedBy: "\n")
            .map { paragraph in paragraph.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        var attachments: [ChapterContent.Attachment] = []
        var units = Array(text.utf16)
        for index in units.indices where (0xE000..<0xF000).contains(units[index]) {
            var attachment = stored.attachments[Int(units[index]) - 0xE000]
            attachment.utf16Offset = index
            attachments.append(attachment)
            units[index] = 0xFFFC
        }
        return (String(decoding: units, as: UTF16.self), attachments)
    }

    /// A small chapter in the stored form: paragraphs of a few characters, some with spaces
    /// and pictures, with style runs over random stretches and over whole paragraphs.
    private func randomChapter(using rng: inout SplitMix64) -> ChapterContent {
        let tokens = ["甲", "乙", "丙", "丁", "a", "b", " ", "甲", "乙", picture]
        var paragraphs: [String] = []
        for _ in 0..<Int.random(in: 1...6, using: &rng) {
            let raw = (0..<Int.random(in: 1...10, using: &rng)).map { _ in tokens.randomElement(using: &rng)! }.joined()
            let paragraph = TextNormalizer.normalize(raw)
            if !paragraph.isEmpty { paragraphs.append(paragraph) }
        }
        let text = paragraphs.joined(separator: "\n")
        let units = Array(text.utf16)
        let attachments = units.indices.filter { units[$0] == 0xFFFC }.enumerated().map {
            ChapterContent.Attachment(utf16Offset: $1, resourceName: "\($0).png")
        }
        var runs: [ChapterContent.StyleRun] = []
        let kinds: [ChapterContent.StyleRun.Kind] = [.emphasis, .strong, .underline, .heading(level: 2), .noIndent]
        if !units.isEmpty {
            for _ in 0..<Int.random(in: 0...4, using: &rng) {
                let lower = Int.random(in: 0..<units.count, using: &rng)
                let upper = Int.random(in: lower + 1...units.count, using: &rng)
                runs.append(.init(range: lower..<upper, kind: kinds.randomElement(using: &rng)!))
            }
            var start = 0
            for paragraph in paragraphs {
                let end = start + paragraph.utf16.count
                if Int.random(in: 0..<4, using: &rng) == 0 { runs.append(.init(range: start..<end, kind: .alignment(.center))) }
                start = end + 1
            }
        }
        return ChapterContent(title: "章", text: text, styleRuns: runs, attachments: attachments)
    }

    /// Rules that match often in such a chapter: literal ones of a few characters (line breaks
    /// among them), and regexes that delete lines, cross lines, reorder captures and repeat.
    /// None can match the empty text.
    private func randomRule(using rng: inout SplitMix64) -> ReplacementRule {
        if Bool.random(using: &rng) {
            let patternTokens = ["甲", "乙", "丙", "丁", "a", "b", " ", "\n", "X"]
            let replacementTokens = ["甲", "乙", "X", "X", " ", "\n", "丁丁"]
            let pattern = (0..<Int.random(in: 1...3, using: &rng)).map { _ in patternTokens.randomElement(using: &rng)! }.joined()
            let replacement = (0..<Int.random(in: 0...3, using: &rng)).map { _ in replacementTokens.randomElement(using: &rng)! }.joined()
            return rule(pattern, replacement)
        }
        let regexes: [(String, String)] = [
            ("甲+", "乙"), ("甲(.)", "$1甲"), ("^乙.*$", ""), ("^.*丙.*$", ""), ("丙[\\s\\S]*?丁", "X"),
            ("(?s)甲.+?乙", ""), ("^(.)", "“$1"), ("\\n甲", "甲"), (" +", " "), ("[甲乙]{2,}", "$0$0"),
            ("丁$", ""), ("(甲)(\\n)(乙)", "$3$2$1"), (".+", ""), ("[^甲\\n]+", "X"), ("\\s+", " "),
            ("([甲乙丁])\\1", "$1"), ("a|b", ""), ("[\\s\\S]+", ""), ("(.)(\\n)", "$2$1"), ("X+丁?", "丙"),
            ("^[ab ]+$", ""), ("乙(?=\\n)", "乙乙"), ("(?<=甲)[^甲]", ""), ("\\S\\n\\S", "\n"),
            // Templates that keep captures where they are (ENG-1), in every arrangement.
            ("甲([^丁\\n]*)丁", "“$1”"), ("([甲乙])([^丙\\n])", "$1\n$2"), ("(甲)(乙)?", "$2-$1\\$1$10$5"),
            ("(?<=(甲))乙(丙)?", "$1$2$1"), ("(.)(.)", "$2$1"), ("(a)|(b)", "$2$1x"), ("(甲+)(乙*)", "$1 $2 $0"),
            ("([^\\n]+)\\n([^\\n]+)", "$2\n$1"), ("(乙)", "X$1Y"), ("(丙)(丁)", "$1$1$2"), ("((甲)乙)", "$2$1"),
        ]
        let (pattern, template) = regexes.randomElement(using: &rng)!
        return rule(pattern, template, regex: true)
    }

    @Test(arguments: 0..<600)
    func shownTextMatchesTheOracleAndTheMapHolds(seed: Int) {
        var rng = SplitMix64(seed: UInt64(seed) &* 104_729 &+ 118)
        let stored = randomChapter(using: &rng)
        #expect(TextNormalizer.isNormalized(stored.text))
        let rules = (0..<Int.random(in: 1...5, using: &rng)).map { _ in randomRule(using: &rng) }
        let replacer = TextReplacer(rules: rules, bookID: "book")
        #expect(replacer.ruleIDs == rules.map(\.id))

        let result = replacer.apply(to: stored)
        #expect(result.stalled.isEmpty)
        let expected = oracle(stored, rules)
        #expect(
            Array(result.chapter.content.text.utf16) == Array(expected.text.utf16),
            "stored \(stored.text.debugDescription), rules \(rules.map { "\($0.pattern.debugDescription) -> \($0.replacement.debugDescription)" })")
        #expect(result.chapter.content.attachments == expected.attachments)
        #expect(result.chapter.content.title == stored.title)
        checkInvariants(stored: stored, shown: result.chapter)

        // The same again, and under a budget that is never reached.
        #expect(replacer.apply(to: stored, budget: .seconds(30)).chapter == result.chapter)
        // A rule left out is a rule that is not there.
        if let left = rules.randomElement(using: &rng) {
            let without = TextReplacer(rules: rules.filter { $0.id != left.id }, bookID: "book").apply(to: stored).chapter
            #expect(replacer.apply(to: stored, skipping: [left.id]).chapter == without)
        }
    }
}
