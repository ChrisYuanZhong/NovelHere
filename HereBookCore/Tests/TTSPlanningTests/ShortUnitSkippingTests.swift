import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

/// Chapters given as sentence lengths (UTF-16 units, back to back from offset 0) and their
/// paragraph indices. At 0.2 s per character, 10 units is 2 s (counts) and 5 is 1 s (short).
private struct LengthBook: SeekTextSource {
    var chapters: [[(length: Int, paragraph: Int)]]
    /// Stored seconds at the speed, keyed by (chapter, sentence index).
    var durations: [TextPosition: TimeInterval] = [:]

    var chapterCount: Int { chapters.count }

    func sentences(inChapter chapterIndex: Int) -> [Sentence] {
        var offset = 0
        return chapters[chapterIndex].map { item in
            defer { offset += item.length }
            return Sentence(range: offset..<(offset + item.length), paragraphIndex: item.paragraph)
        }
    }

    func text(ofChapter chapterIndex: Int) -> String { "" }

    func audioDuration(ofSentence sentenceIndex: Int, inChapter chapterIndex: Int) -> TimeInterval? {
        durations[TextPosition(chapterIndex: chapterIndex, utf16Offset: sentenceIndex)]
    }

    /// One sentence per paragraph.
    init(_ chapters: [[Int]]) {
        self.chapters = chapters.map { $0.enumerated().map { (length: $0.element, paragraph: $0.offset) } }
    }

    init(paragraphs chapters: [[(length: Int, paragraph: Int)]]) {
        self.chapters = chapters
    }
}

@Suite struct ShortUnitSkippingTests {
    private func seek(
        _ amount: Int, _ unit: SeekUnit, _ direction: SeekDirection, from position: (Int, Int), in book: LengthBook,
        skipping: ShortUnitSkipping = .default, speed: Double = 1, secondsPerCharacter: Double = 0.2
    ) -> SeekResult {
        SeekUnits(speed: speed, secondsPerCharacter: secondsPerCharacter, shortUnits: skipping).target(
            for: SeekRequest(amount: amount, unit: unit, direction: direction),
            from: TextPosition(chapterIndex: position.0, utf16Offset: position.1), in: book)
    }

    private func at(_ chapter: Int, _ offset: Int, _ boundary: SeekResult.Boundary? = nil) -> SeekResult {
        SeekResult(position: TextPosition(chapterIndex: chapter, utf16Offset: offset), boundary: boundary)
    }

    /// Chapter 0: sentences at 0 (2 s), 10 (1 s, short), 15 (2 s), 25 (2 s).
    /// Chapter 1: sentences at 0 (1 s, short, the chapter's first) and 5 (2 s).
    private let book = LengthBook([[10, 5, 10, 10], [5, 10]])

    @Test func aShortSentenceIsPassedOverGoingBackOnly() {
        // Forward counts every sentence.
        #expect(seek(1, .sentence, .forward, from: (0, 0), in: book) == at(0, 10))
        #expect(seek(2, .sentence, .forward, from: (0, 0), in: book) == at(0, 15))
        // Back one sentence from just after a short one goes back two.
        #expect(seek(1, .sentence, .backward, from: (0, 15), in: book) == at(0, 0))
        #expect(seek(1, .sentence, .backward, from: (0, 25), in: book) == at(0, 15))
        #expect(seek(2, .sentence, .backward, from: (0, 25), in: book) == at(0, 0))
    }

    @Test func repeatSentenceGoesWithTheSentenceBefore() {
        #expect(seek(0, .sentence, .backward, from: (0, 12), in: book) == at(0, 0))
        #expect(seek(0, .sentence, .backward, from: (0, 20), in: book) == at(0, 15))
        // A short sentence inside: back one goes from the sentence it goes with.
        #expect(seek(1, .sentence, .backward, from: (0, 12), in: book) == at(0, 0, .bookStart))
    }

    @Test func aChaptersFirstSentenceAlwaysCounts() {
        #expect(seek(1, .sentence, .forward, from: (0, 25), in: book) == at(1, 0))
        #expect(seek(1, .sentence, .backward, from: (1, 5), in: book) == at(1, 0))
        #expect(seek(0, .sentence, .backward, from: (1, 2), in: book) == at(1, 0))
    }

    @Test func offOrShorterThanZeroCountsEverySentence() {
        #expect(seek(1, .sentence, .backward, from: (0, 15), in: book, skipping: .off) == at(0, 10))
        #expect(seek(0, .sentence, .backward, from: (0, 12), in: book, skipping: .off) == at(0, 10))
        // Exactly the threshold counts.
        let shorter = ShortUnitSkipping(shorterThan: 1, limit: 10)
        #expect(seek(1, .sentence, .backward, from: (0, 15), in: book, skipping: shorter) == at(0, 10))
    }

    @Test func durationsAreMeasuredAtNormalSpeed() {
        // At 2× the pace is 0.1 s per character, so a 10-unit sentence is 1 s heard but 2 s at 1×.
        #expect(seek(1, .sentence, .backward, from: (0, 15), in: book, speed: 2, secondsPerCharacter: 0.1) == at(0, 0))
        // Stored audio wins over the estimate: 0.9 s at 2× is 1.8 s at 1×, short.
        var stored = book
        stored.durations[TextPosition(chapterIndex: 0, utf16Offset: 2)] = 0.9
        #expect(seek(1, .sentence, .backward, from: (0, 25), in: stored, speed: 2, secondsPerCharacter: 0.1) == at(0, 0))
        // 1.1 s at 2× is 2.2 s at 1×: it counts.
        stored.durations[TextPosition(chapterIndex: 0, utf16Offset: 2)] = 1.1
        #expect(seek(1, .sentence, .backward, from: (0, 25), in: stored, speed: 2, secondsPerCharacter: 0.1) == at(0, 15))
        // Silent (0 s) sentences are short.
        stored.durations[TextPosition(chapterIndex: 0, utf16Offset: 3)] = 0
        #expect(seek(0, .sentence, .backward, from: (0, 27), in: stored, speed: 2, secondsPerCharacter: 0.1) == at(0, 15))
    }

    /// 2 s, seven short 1 s sentences (10, 15, ..., 40), 2 s at 45.
    private let run = LengthBook([[10, 5, 5, 5, 5, 5, 5, 5, 10]])

    @Test func aRunOfShortSentencesIsPassedOverUpToTheLimit() {
        #expect(seek(1, .sentence, .forward, from: (0, 0), in: run) == at(0, 10))
        #expect(seek(1, .sentence, .backward, from: (0, 45), in: run) == at(0, 0))
        let three = ShortUnitSkipping(shorterThan: 2, limit: 3)
        // Three seconds passed over; the fourth short sentence would pass the limit and counts.
        #expect(seek(0, .sentence, .backward, from: (0, 42), in: run, skipping: three) == at(0, 25))
        #expect(seek(1, .sentence, .backward, from: (0, 45), in: run, skipping: three) == at(0, 25))
    }

    @Test func theBooksEnds() {
        // Forward lands on a short last sentence like any other.
        #expect(seek(1, .sentence, .forward, from: (0, 0), in: LengthBook([[10, 5]])) == at(0, 10))
        #expect(seek(2, .sentence, .forward, from: (0, 0), in: LengthBook([[10, 5]])) == at(0, 10, .bookEnd))
        // Back from the second sentence: the short first one counts as the chapter's first.
        #expect(seek(1, .sentence, .backward, from: (0, 7), in: LengthBook([[5, 10]])) == at(0, 0))
    }

    @Test func aShortParagraphIsPassedOverGoingBackOnly() {
        // Paragraph 0: 0, 10 (4 s); paragraph 1: 20 (1 s, short); paragraph 2: 25 (2 s);
        // paragraph 3: 35, 40 (two short sentences, 2 s together: counts).
        let paragraphs = LengthBook(paragraphs: [[(10, 0), (10, 0), (5, 1), (10, 2), (5, 3), (5, 3)]])
        #expect(seek(1, .paragraph, .forward, from: (0, 0), in: paragraphs) == at(0, 20))
        #expect(seek(1, .paragraph, .backward, from: (0, 30), in: paragraphs) == at(0, 0))
        #expect(seek(1, .paragraph, .forward, from: (0, 25), in: paragraphs) == at(0, 35))
        #expect(seek(0, .sentence, .backward, from: (0, 22), in: paragraphs) == at(0, 10))
        #expect(seek(1, .paragraph, .backward, from: (0, 30), in: paragraphs, skipping: .off) == at(0, 20))
    }
}
