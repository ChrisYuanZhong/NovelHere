import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

private struct FakeBook: SeekTextSource {
    var texts: [String]
    /// Keyed by (chapter, sentence index).
    var durations: [TextPosition: TimeInterval] = [:]

    var chapterCount: Int { texts.count }
    func sentences(inChapter chapterIndex: Int) -> [Sentence] { SentenceSplitter().sentences(in: texts[chapterIndex]) }
    func text(ofChapter chapterIndex: Int) -> String { texts[chapterIndex] }
    func audioDuration(ofSentence sentenceIndex: Int, inChapter chapterIndex: Int) -> TimeInterval? {
        durations[TextPosition(chapterIndex: chapterIndex, utf16Offset: sentenceIndex)]
    }
}

/// Every sentence is 10 UTF-16 units long.
///   chapter 0: sentences at 0, 10, 20 (paragraph 0) and 31, 41 (paragraph 1)
///   chapter 1: no text
///   chapter 2: sentences at 0, 10 (paragraph 0) and 21 (paragraph 1)
private let chineseBook = FakeBook(texts: [
    "一二三四五六七八九。甲乙丙丁戊己庚辛壬。子丑寅卯辰巳午未申。\n春夏秋冬东西南北中。金木水火土日月星辰。",
    "",
    "天地玄黄宇宙洪荒日。月盈昃辰宿列张寒来。\n暑往秋收冬藏闰余成。",
])

/// Sentences at 0, 27 and 52; words at 0 4 10 16 20 | 27 32 36 41 45 | 52 57 60 67 73.
private let latinBook = FakeBook(texts: ["The quick brown fox jumps. Over the lazy dog today. Then it sleeps again now."])

private typealias Boundary = SeekResult.Boundary

@Suite struct SeekUnitsTests {
    /// 0.2 s per character: every sentence of the Chinese book is 2 s of audio.
    private func seek(
        _ amount: Int, _ unit: SeekUnit, _ direction: SeekDirection, from position: (Int, Int),
        in book: FakeBook = chineseBook, speed: Double = 1
    ) -> SeekResult {
        SeekUnits(speed: speed, secondsPerCharacter: 0.2).target(
            for: SeekRequest(amount: amount, unit: unit, direction: direction),
            from: TextPosition(chapterIndex: position.0, utf16Offset: position.1),
            in: book
        )
    }

    private func result(_ chapter: Int, _ offset: Int, _ boundary: Boundary? = nil) -> SeekResult {
        SeekResult(position: TextPosition(chapterIndex: chapter, utf16Offset: offset), boundary: boundary)
    }

    @Test func fixtureLayout() {
        #expect(chineseBook.sentences(inChapter: 0).map(\.range.lowerBound) == [0, 10, 20, 31, 41])
        #expect(chineseBook.sentences(inChapter: 0).map(\.paragraphIndex) == [0, 0, 0, 1, 1])
        #expect(chineseBook.sentences(inChapter: 1).isEmpty)
        #expect(chineseBook.sentences(inChapter: 2).map(\.range.lowerBound) == [0, 10, 21])
        #expect(latinBook.sentences(inChapter: 0).map(\.range) == [0..<27, 27..<52, 52..<77])
    }

    // MARK: - Sentences

    @Test func sentences() {
        #expect(seek(1, .sentence, .forward, from: (0, 5)) == result(0, 10))
        #expect(seek(1, .sentence, .backward, from: (0, 15)) == result(0, 0))      // previous sentence, not a restart
        #expect(seek(0, .sentence, .backward, from: (0, 15)) == result(0, 10))     // amount 0 = restart
        #expect(seek(1, .sentence, .forward, from: (0, 30)) == result(0, 31))      // on the paragraph break
        #expect(seek(3, .sentence, .forward, from: (0, 0)) == result(0, 31))
        #expect(seek(-1, .sentence, .forward, from: (0, 15)) == result(0, 0))      // negative amount reverses
        #expect(seek(-1, .sentence, .backward, from: (0, 15)) == result(0, 20))
    }

    @Test func sentencesAcrossChapters() {
        // Chapter 1 has no text and is passed over.
        #expect(seek(1, .sentence, .forward, from: (0, 45)) == result(2, 0))
        #expect(seek(2, .sentence, .forward, from: (0, 45)) == result(2, 10))
        #expect(seek(1, .sentence, .backward, from: (2, 5)) == result(0, 41))
        #expect(seek(4, .sentence, .backward, from: (2, 15)) == result(0, 20))
    }

    @Test func sentencesClampAtTheEnds() {
        #expect(seek(100, .sentence, .forward, from: (2, 0)) == result(2, 21, .bookEnd))
        #expect(seek(1, .sentence, .forward, from: (2, 25)) == result(2, 21, .bookEnd))
        #expect(seek(100, .sentence, .backward, from: (2, 5)) == result(0, 0, .bookStart))
        #expect(seek(1, .sentence, .backward, from: (0, 3)) == result(0, 0, .bookStart))
        #expect(seek(Int.max, .sentence, .forward, from: (0, 0)) == result(2, 21, .bookEnd))
        #expect(seek(Int.min, .sentence, .forward, from: (2, 25)) == result(0, 0, .bookStart))
    }

    // MARK: - Paragraphs

    @Test func paragraphs() {
        #expect(seek(1, .paragraph, .forward, from: (0, 5)) == result(0, 31))
        #expect(seek(2, .paragraph, .forward, from: (0, 5)) == result(2, 0))
        #expect(seek(1, .paragraph, .forward, from: (2, 5)) == result(2, 21))
        #expect(seek(1, .paragraph, .backward, from: (0, 45)) == result(0, 0))
        #expect(seek(1, .paragraph, .backward, from: (2, 25)) == result(2, 0))
        #expect(seek(1, .paragraph, .backward, from: (2, 15)) == result(0, 31))
        #expect(seek(0, .paragraph, .forward, from: (0, 45)) == result(0, 41))
    }

    @Test func paragraphsClampAtTheEnds() {
        // No next paragraph: stay on the current sentence.
        #expect(seek(1, .paragraph, .forward, from: (2, 25)) == result(2, 21, .bookEnd))
        #expect(seek(1, .paragraph, .forward, from: (0, 45), in: FakeBook(texts: [chineseBook.texts[0]])) == result(0, 41, .bookEnd))
        // Three more paragraphs exist; the fourth step fails.
        #expect(seek(5, .paragraph, .forward, from: (0, 0)) == result(2, 21, .bookEnd))
        #expect(seek(5, .paragraph, .backward, from: (2, 25)) == result(0, 0, .bookStart))
        #expect(seek(1, .paragraph, .backward, from: (0, 15)) == result(0, 0, .bookStart))
    }

    // MARK: - Chapters

    @Test func chapters() {
        #expect(seek(1, .chapter, .forward, from: (0, 15)) == result(1, 0))        // a chapter without text is still a chapter
        #expect(seek(2, .chapter, .forward, from: (0, 15)) == result(2, 0))
        #expect(seek(1, .chapter, .backward, from: (2, 15)) == result(1, 0))
        #expect(seek(2, .chapter, .backward, from: (2, 15)) == result(0, 0))
        #expect(seek(1, .chapter, .forward, from: (1, 0)) == result(2, 0))
        #expect(seek(1, .chapter, .backward, from: (1, 0)) == result(0, 0))
    }

    @Test func chaptersClampAtTheEnds() {
        #expect(seek(5, .chapter, .forward, from: (0, 15)) == result(2, 0, .bookEnd))
        // "Next chapter" in the last chapter must not jump back to its start.
        #expect(seek(1, .chapter, .forward, from: (2, 15)) == result(2, 10, .bookEnd))
        #expect(seek(1, .chapter, .backward, from: (0, 15)) == result(0, 0, .bookStart))
        #expect(seek(3, .chapter, .backward, from: (2, 15)) == result(0, 0, .bookStart))
        #expect(seek(Int.max, .chapter, .forward, from: (1, 0)) == result(2, 0, .bookEnd))
        #expect(seek(Int.max, .chapter, .backward, from: (1, 0)) == result(0, 0, .bookStart))
    }

    // MARK: - Characters

    @Test func charactersLandOnTheContainingSentence() {
        #expect(seek(25, .character, .forward, from: (0, 0)) == result(0, 20))
        #expect(seek(5, .character, .forward, from: (0, 28)) == result(0, 31))
        #expect(seek(3, .character, .backward, from: (0, 15)) == result(0, 10))
        #expect(seek(3, .character, .backward, from: (0, 10)) == result(0, 0))
        #expect(seek(25, .character, .backward, from: (0, 45)) == result(0, 20))
    }

    @Test func aSeekAlwaysMovesWhenItCan() {
        // Three characters ahead is still the current sentence: go to the next one instead.
        #expect(seek(3, .character, .forward, from: (0, 0)) == result(0, 10))
        #expect(seek(1, .word, .forward, from: (0, 12)) == result(0, 20))
        #expect(seek(1, .second, .forward, from: (0, 0)) == result(0, 10))
        // One second back from a sentence start is still that sentence: go to the previous one.
        #expect(seek(1, .second, .backward, from: (0, 20)) == result(0, 10))
    }

    @Test func charactersAcrossChaptersAndAtTheEnds() {
        // 51 units are left in chapter 0; the other 9 land in the first sentence of chapter 2.
        #expect(seek(60, .character, .forward, from: (0, 0)) == result(2, 0))
        #expect(seek(65, .character, .forward, from: (0, 0)) == result(2, 10))
        #expect(seek(15, .character, .backward, from: (2, 5)) == result(0, 41))
        #expect(seek(1000, .character, .forward, from: (0, 0)) == result(2, 21, .bookEnd))
        #expect(seek(1000, .character, .backward, from: (2, 25)) == result(0, 0, .bookStart))
        #expect(seek(3, .character, .backward, from: (0, 2)) == result(0, 0, .bookStart))
        #expect(seek(3, .character, .forward, from: (2, 25)) == result(2, 21, .bookEnd))
    }

    // MARK: - Words

    @Test func wordStarts() {
        #expect(SeekUnits.wordStarts(in: "Hello 世界 foo") == [0, 6, 7, 9])
        #expect(SeekUnits.wordStarts(in: "你好，world！") == [0, 1, 2, 3, 8])
        #expect(SeekUnits.wordStarts(in: "a\u{0301}b c\n d") == [0, 4, 7])
        #expect(SeekUnits.wordStarts(in: "😀 x") == [0, 3])
        #expect(SeekUnits.wordStarts(in: " \u{FFFC} ") == [])
        #expect(SeekUnits.wordStarts(in: latinBook.texts[0]) == [0, 4, 10, 16, 20, 27, 32, 36, 41, 45, 52, 57, 60, 67, 73])
    }

    @Test func aChineseWordIsACharacter() {
        // Inside a paragraph the two units agree. (Across one they differ by the paragraph
        // break, which is a character but not a word.)
        for amount in [1, 5, 9, 10, 15, 20, 25, 29] {
            #expect(seek(amount, .word, .forward, from: (0, 0)) == seek(amount, .character, .forward, from: (0, 0)))
            #expect(seek(amount, .word, .backward, from: (0, 29)) == seek(amount, .character, .backward, from: (0, 29)))
        }
        #expect(seek(30, .character, .forward, from: (0, 0)) == result(0, 20))
        #expect(seek(25, .word, .forward, from: (0, 0)) == result(0, 20))
        #expect(seek(30, .word, .forward, from: (0, 0)) == result(0, 31))
        #expect(seek(12, .word, .backward, from: (0, 45)) == result(0, 31))
        #expect(seek(8, .word, .backward, from: (2, 5)) == result(0, 41))
    }

    @Test func aLatinWordIsWhitespaceDelimited() {
        #expect(seek(5, .word, .forward, from: (0, 0), in: latinBook) == result(0, 27))
        #expect(seek(10, .word, .forward, from: (0, 0), in: latinBook) == result(0, 52))
        // Ten characters are two words: still the first sentence, so only one sentence forward.
        #expect(seek(10, .character, .forward, from: (0, 0), in: latinBook) == result(0, 27))
        #expect(seek(3, .word, .backward, from: (0, 41), in: latinBook) == result(0, 27))
        #expect(seek(4, .word, .backward, from: (0, 41), in: latinBook) == result(0, 0))
        #expect(seek(100, .word, .backward, from: (0, 41), in: latinBook) == result(0, 0, .bookStart))
        #expect(seek(100, .word, .forward, from: (0, 41), in: latinBook) == result(0, 52, .bookEnd))
    }

    // MARK: - Listening time

    @Test func secondsLandOnTheNearestSentenceStart() {
        // From the middle of sentence 0, the next sentences start in 1, 3, 5 and 7 s.
        #expect(seek(5, .second, .forward, from: (0, 5)) == result(0, 31))
        #expect(seek(4, .second, .forward, from: (0, 5)) == result(0, 20))
        #expect(seek(6, .second, .forward, from: (0, 5)) == result(0, 31))
        #expect(seek(7, .second, .forward, from: (0, 5)) == result(0, 41))
        // From the middle of sentence 2, earlier sentences started 1, 3 and 5 s ago.
        #expect(seek(3, .second, .backward, from: (0, 25)) == result(0, 10))
        #expect(seek(1, .second, .backward, from: (0, 25)) == result(0, 20))
        #expect(seek(5, .second, .backward, from: (0, 25)) == result(0, 0))
    }

    /// The speed is synthesized (design-2 §1.7): stored audio and a measured pace are
    /// listening time already, so a step of 5 s is 5 s at every speed. Only the default
    /// pace, for text with no audio, depends on the speed: the 1x seed divided by it.
    @Test func secondsAreListeningTimeAndOnlyTheDefaultPaceDependsOnTheSpeed() {
        #expect(seek(5, .second, .forward, from: (0, 0), speed: 2) == result(0, 20))
        #expect(seek(5, .second, .forward, from: (0, 0), speed: 1) == result(0, 20))
        #expect(seek(3, .second, .backward, from: (2, 0), speed: 2) == result(0, 41))
        #expect(seek(3, .second, .backward, from: (2, 0), speed: 1) == result(0, 41))

        let seed = BufferPolicy.defaultSecondsPerCharacter
        #expect(SeekUnits().secondsPerCharacter == seed)
        #expect(abs(SeekUnits(speed: 2).secondsPerCharacter - seed / 2) < 1e-12)
        #expect(abs(SeekUnits(speed: 0.5).secondsPerCharacter - seed * 2) < 1e-12)
        #expect(abs(SeekUnits(speed: 2, secondsPerCharacter: -1).secondsPerCharacter - seed / 2) < 1e-12)
        #expect(SeekUnits(speed: .nan).secondsPerCharacter == seed)
        // At 2x with the default pace a sentence of ten characters lasts 1.07 s: 5 s ahead
        // lands on the next text, chapter 2 (5.35 s; chapter 1 has none).
        let units = SeekUnits(speed: 2)
        let target = units.target(
            for: SeekRequest(amount: 5, unit: .second, direction: .forward), from: TextPosition(chapterIndex: 0, utf16Offset: 0),
            in: chineseBook)
        #expect(target == result(2, 0))
    }

    @Test func minutesAndTheEndsOfTheBook() {
        // The whole book is 16 s of audio.
        #expect(seek(1, .minute, .forward, from: (0, 0)) == result(2, 21, .bookEnd))
        #expect(seek(1, .minute, .backward, from: (2, 25)) == result(0, 0, .bookStart))
        #expect(seek(60, .second, .backward, from: (0, 25)) == result(0, 0, .bookStart))
        // The last sentence starts 14 s in: 15 s lands on it without running off the end.
        #expect(seek(15, .second, .forward, from: (0, 0)) == result(2, 21))
        #expect(seek(1, .second, .forward, from: (2, 25)) == result(2, 21, .bookEnd))
        #expect(seek(1, .second, .backward, from: (0, 0)) == result(0, 0, .bookStart))

        // A minute is 60 seconds.
        let long = FakeBook(texts: [String(repeating: "一二三四五六七八九。", count: 100)])
        #expect(seek(1, .minute, .forward, from: (0, 0), in: long) == result(0, 300))
        #expect(seek(1, .minute, .forward, from: (0, 0), in: long) == seek(60, .second, .forward, from: (0, 0), in: long))
        // Listening time at every speed (design-2 §1.7): 2 minutes back is 60 sentences.
        #expect(seek(2, .minute, .backward, from: (0, 900), in: long, speed: 0.5) == result(0, 300))
    }

    @Test func storedDurationsReplaceTheEstimate() {
        var book = chineseBook
        // Sentence 1 of chapter 0 really takes 10 s: 5 s ahead of (0, 5) is now inside it.
        book.durations[TextPosition(chapterIndex: 0, utf16Offset: 1)] = 10
        #expect(seek(5, .second, .forward, from: (0, 5), in: book) == result(0, 10))
        // Looking back from (0, 25), sentence 2 started 1 s ago and sentence 1 11 s ago.
        #expect(seek(5, .second, .backward, from: (0, 25), in: book) == result(0, 20))
        #expect(seek(7, .second, .backward, from: (0, 25), in: book) == result(0, 10))
        #expect(seek(7, .second, .backward, from: (0, 25)) == result(0, 0, .bookStart))   // estimate: only 5 s exist

        // A skipped sentence takes no time and is passed over.
        book.durations[TextPosition(chapterIndex: 0, utf16Offset: 1)] = 0
        #expect(seek(5, .second, .forward, from: (0, 5), in: book) == result(0, 41))
    }

    // MARK: - Odd positions and books

    @Test func positionsOutsideTheBookAreClamped() {
        #expect(seek(1, .sentence, .forward, from: (99, 0)) == result(2, 21, .bookEnd))
        #expect(seek(1, .sentence, .backward, from: (99, 0)) == result(2, 10))
        #expect(seek(1, .sentence, .forward, from: (-5, 7)) == result(0, 10))
        #expect(seek(1, .sentence, .backward, from: (-5, 7)) == result(0, 0, .bookStart))
        #expect(seek(1, .sentence, .forward, from: (0, 9999)) == result(2, 0))
        #expect(seek(1, .sentence, .forward, from: (0, -3)) == result(0, 10))
        #expect(seek(1, .chapter, .backward, from: (99, 0)) == result(1, 0))
    }

    @Test func fromAChapterWithoutText() {
        #expect(seek(1, .sentence, .forward, from: (1, 0)) == result(2, 0))
        #expect(seek(1, .sentence, .backward, from: (1, 0)) == result(0, 41))
        #expect(seek(0, .sentence, .forward, from: (1, 0)) == result(2, 0))
        #expect(seek(1, .paragraph, .backward, from: (1, 0)) == result(0, 31))
        #expect(seek(3, .second, .forward, from: (1, 0)) == result(2, 10))
        #expect(seek(15, .character, .forward, from: (1, 0)) == result(2, 10))
    }

    @Test func booksWithoutText() {
        let none = FakeBook(texts: [])
        #expect(seek(1, .sentence, .forward, from: (3, 7), in: none) == result(0, 0))
        let blank = FakeBook(texts: ["", ""])
        #expect(seek(1, .sentence, .forward, from: (1, 4), in: blank) == result(1, 0))
        #expect(seek(1, .second, .backward, from: (0, 0), in: blank) == result(0, 0))
        #expect(seek(1, .chapter, .forward, from: (0, 0), in: blank) == result(1, 0))
        #expect(seek(1, .chapter, .forward, from: (1, 0), in: blank) == result(1, 0, .bookEnd))
    }

    @Test func everyResultIsASentenceStartInTheRightDirection() {
        var rng = SplitMix64(seed: 31)
        for book in [chineseBook, latinBook] {
            var starts: Set<TextPosition> = []
            var positions: [TextPosition] = []
            for chapter in 0..<book.chapterCount {
                let sentences = book.sentences(inChapter: chapter)
                if sentences.isEmpty { starts.insert(TextPosition(chapterIndex: chapter)) }   // chapter seeks may land here
                for sentence in sentences {
                    starts.insert(TextPosition(chapterIndex: chapter, utf16Offset: sentence.range.lowerBound))
                    positions += sentence.range.map { TextPosition(chapterIndex: chapter, utf16Offset: $0) }
                }
            }
            for _ in 0..<3000 {
                let position = positions.randomElement(using: &rng)!
                let request = SeekRequest(
                    amount: Int.random(in: 1...40, using: &rng),
                    unit: SeekUnit.allCases.randomElement(using: &rng)!,
                    direction: SeekDirection.allCases.randomElement(using: &rng)!
                )
                let units = SeekUnits(speed: [0.5, 1, 2, 3].randomElement(using: &rng)!, secondsPerCharacter: 0.2)
                let result = units.target(for: request, from: position, in: book)
                let restart = units.target(for: SeekRequest(amount: 0, unit: .sentence, direction: .forward), from: position, in: book).position

                #expect(starts.contains(result.position), "\(request) from \(position)")
                switch (request.direction, result.boundary) {
                case (.forward, nil): #expect(result.position > position, "\(request) from \(position)")
                case (.forward, _): #expect(result.position >= restart, "\(request) from \(position)")
                case (.backward, nil): #expect(result.position < position, "\(request) from \(position)")
                case (.backward, _): #expect(result.position <= position, "\(request) from \(position)")
                }
                #expect(result.boundary != (request.direction == .forward ? Boundary.bookStart : .bookEnd))
            }
        }
    }
}
