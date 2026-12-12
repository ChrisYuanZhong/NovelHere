import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

@Suite struct PiecePlannerTests {
    // MARK: - Invariants checked for every mode

    /// Pieces cover the hole in order with whole sentences, each has something to say, and all
    /// derived fields agree with the sentences.
    private func checkPartition(
        _ pieces: [PlannedPiece], hole: Range<Int>, planner: PiecePlanner,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let sentences = planner.sentences
        guard !spokenIndices(sentences, in: hole).isEmpty else {
            #expect(pieces.isEmpty, sourceLocation: sourceLocation)
            return
        }
        #expect(pieces.first?.sentenceRange.lowerBound == hole.lowerBound, sourceLocation: sourceLocation)
        #expect(pieces.last?.sentenceRange.upperBound == hole.upperBound, sourceLocation: sourceLocation)
        for (previous, next) in zip(pieces, pieces.dropFirst()) {
            #expect(previous.sentenceRange.upperBound == next.sentenceRange.lowerBound, sourceLocation: sourceLocation)
        }
        for piece in pieces {
            let spoken = spokenIndices(sentences, in: piece.sentenceRange)
            #expect(!spoken.isEmpty, sourceLocation: sourceLocation)
            #expect(piece.characterCount == spoken.reduce(0) { $0 + sentences[$1].characterCount }, sourceLocation: sourceLocation)
            #expect(piece.characterCount <= piece.sizeLimit || spoken.count == 1, sourceLocation: sourceLocation)
            #expect(piece.sizeLimit <= planner.requestSize, sourceLocation: sourceLocation)
            #expect(
                piece.utf16Range == sentences[piece.sentenceRange.lowerBound].storedRange.lowerBound
                    ..< sentences[piece.sentenceRange.upperBound - 1].storedRange.upperBound,
                sourceLocation: sourceLocation
            )
            #expect(
                piece.sentences == spoken.map {
                    StoredPiece.SentenceEntry(utf16Range: sentences[$0].storedRange, hash: sentences[$0].hash!)
                },
                sourceLocation: sourceLocation
            )
            // Chinese text: sentences joined directly, paragraphs by "\n".
            var expectedText = ""
            for (position, index) in spoken.enumerated() {
                if position > 0, sentences[index].sentence.paragraphIndex != sentences[spoken[position - 1]].sentence.paragraphIndex {
                    expectedText += "\n"
                }
                expectedText += sentences[index].ttsText
            }
            #expect(piece.ttsText == expectedText, sourceLocation: sourceLocation)
        }
    }

    /// Why each piece (except the last) ended where it did.
    private func checkEndings(_ pieces: [PlannedPiece], planner: PiecePlanner) {
        let sentences = planner.sentences
        for (piece, following) in zip(pieces, pieces.dropFirst()) {
            let spoken = spokenIndices(sentences, in: piece.sentenceRange)
            let next = sentences[spokenIndices(sentences, in: following.sentenceRange)[0]]
            let last = sentences[spoken[spoken.count - 1]]
            let overflows = piece.characterCount + next.characterCount > piece.sizeLimit
            let fullEnough = Double(piece.characterCount) >= 0.4 * Double(piece.sizeLimit)
            if next.sentence.paragraphIndex != last.sentence.paragraphIndex {
                // At a paragraph boundary: nothing more fitted, or the piece was full enough to
                // prefer this boundary over cutting the next paragraph.
                #expect(overflows || fullEnough)
            } else {
                // Inside a paragraph: only because the next sentence did not fit and there was
                // no paragraph boundary to fall back to.
                #expect(overflows)
                var count = 0
                for (position, index) in spoken.enumerated() {
                    if position > 0, sentences[index].sentence.paragraphIndex != sentences[spoken[position - 1]].sentence.paragraphIndex {
                        #expect(Double(count) < 0.4 * Double(piece.sizeLimit))
                    }
                    count += sentences[index].characterCount
                }
            }
        }
    }

    private func randomHole(count: Int, using rng: inout SplitMix64) -> Range<Int> {
        let lower = Int.random(in: 0..<count, using: &rng)
        return lower..<Int.random(in: lower...count, using: &rng)
    }

    @Test func steadyAndCappedInvariantsOnRandomText() {
        var rng = SplitMix64(seed: 2026)
        for round in 0..<60 {
            let text = randomChapterText(paragraphs: Int.random(in: 1...60, using: &rng), using: &rng)
            let sentences = ttsSentences(for: text)
            let requestSize = [50, 137, 300, 700, 1000][round % 5]
            let planner = PiecePlanner(sentences: sentences, requestSize: requestSize)
            for hole in [0..<sentences.count, randomHole(count: sentences.count, using: &rng)] {
                let steady = planner.plan(hole: hole)
                checkPartition(steady, hole: hole, planner: planner)
                checkEndings(steady, planner: planner)
                #expect(steady.allSatisfy { $0.sizeLimit == requestSize })

                let capped = planner.plan(hole: hole, mode: .capped(maxCharacters: 80))
                checkPartition(capped, hole: hole, planner: planner)
                checkEndings(capped, planner: planner)
                #expect(capped.allSatisfy { $0.sizeLimit == min(80, requestSize) })
            }
        }
    }

    @Test func planningIsDeterministic() {
        var rng = SplitMix64(seed: 1)
        let text = randomChapterText(paragraphs: 40, using: &rng)
        let sentences = ttsSentences(for: text)
        let planner = PiecePlanner(sentences: sentences, requestSize: 300)
        #expect(planner.plan(hole: 0..<sentences.count) == planner.plan(hole: 0..<sentences.count))
    }

    // MARK: - Sizing rules, by example

    @Test func requestSizeIsClamped() {
        #expect(PiecePlanner(sentences: [], requestSize: 10).requestSize == 50)
        #expect(PiecePlanner(sentences: [], requestSize: 5000).requestSize == 4_096)
        #expect(PiecePlanner(sentences: [], requestSize: 700).requestSize == 700)
        // design-2 §2.1: the default later size is 1,000 (build 1: 300).
        #expect(PiecePlanner(sentences: []).requestSize == 1000)
    }

    @Test func fillsUpToTheRequestSizeAndNeverAbove() {
        let planner = PiecePlanner(sentences: syntheticSentences(Array(repeating: 30, count: 10)), requestSize: 100)
        let pieces = planner.plan(hole: 0..<10)
        #expect(pieces.map(\.sentenceRange) == [0..<3, 3..<6, 6..<9, 9..<10])
        #expect(pieces.map(\.characterCount) == [90, 90, 90, 30])
    }

    @Test func exactFitIsAllowed() {
        let planner = PiecePlanner(sentences: syntheticSentences([50, 50, 50]), requestSize: 100)
        #expect(planner.plan(hole: 0..<3).map(\.sentenceRange) == [0..<2, 2..<3])
    }

    @Test func aSentenceAboveTheSizeIsItsOwnPiece() {
        let planner = PiecePlanner(sentences: syntheticSentences([20, 200, 20, 20]), requestSize: 100)
        let pieces = planner.plan(hole: 0..<4)
        #expect(pieces.map(\.sentenceRange) == [0..<1, 1..<2, 2..<4])
        #expect(pieces.map(\.characterCount) == [20, 200, 40])
    }

    @Test func prefersTheParagraphBoundaryWhenFullEnough() {
        // Paragraph 0: 30 + 30, paragraph 1: 30 + 30 + 30. Limit 100: the fourth sentence does
        // not fit; rather than cut paragraph 1 after one sentence, end after paragraph 0 (60%).
        let sentences = syntheticSentences([30, 30, 30, 30, 30], paragraphs: [0, 0, 1, 1, 1])
        let pieces = PiecePlanner(sentences: sentences, requestSize: 100).plan(hole: 0..<5)
        #expect(pieces.map(\.sentenceRange) == [0..<2, 2..<5])
    }

    @Test func ignoresAParagraphBoundaryBelowFortyPercent() {
        // Paragraph 0 is only 30% of the limit: keep filling and cut inside paragraph 1.
        let sentences = syntheticSentences([30, 30, 30, 30], paragraphs: [0, 1, 1, 1])
        let pieces = PiecePlanner(sentences: sentences, requestSize: 100).plan(hole: 0..<4)
        #expect(pieces.map(\.sentenceRange) == [0..<3, 3..<4])
    }

    @Test func usesTheLastEligibleParagraphBoundary() {
        // Boundaries after 40 and after 80 characters; the limit of 100 is hit inside paragraph 2.
        let sentences = syntheticSentences([40, 40, 15, 15], paragraphs: [0, 1, 2, 2])
        let pieces = PiecePlanner(sentences: sentences, requestSize: 100).plan(hole: 0..<4)
        #expect(pieces.map(\.sentenceRange) == [0..<2, 2..<4])
    }

    @Test func keepsFillingAcrossShortParagraphs() {
        // Web-novel paragraphs of one sentence each: the boundary where the limit is hit wins.
        let sentences = syntheticSentences([30, 30, 30, 30], paragraphs: [0, 1, 2, 3])
        let pieces = PiecePlanner(sentences: sentences, requestSize: 100).plan(hole: 0..<4)
        #expect(pieces.map(\.sentenceRange) == [0..<3, 3..<4])
    }

    @Test func skippedSentencesRideAlongWithoutCounting() {
        //            0:skip  1:30  2:skip  3:30  4:skip  5:30  6:skip
        let sentences = syntheticSentences([99, 30, 99, 30, 99, 30, 99], skipped: [0, 2, 4, 6])
        let planner = PiecePlanner(sentences: sentences, requestSize: 60)
        let pieces = planner.plan(hole: 0..<7)
        #expect(pieces.map(\.sentenceRange) == [0..<5, 5..<7])
        #expect(pieces.map(\.characterCount) == [60, 30])
        #expect(pieces[0].sentences.count == 2)
        #expect(pieces[0].ttsText == "句1。句3。")
        checkPartition(pieces, hole: 0..<7, planner: planner)

        #expect(planner.plan(hole: 0..<1).isEmpty)        // nothing to say
        #expect(planner.plan(hole: 6..<7).isEmpty)
        #expect(planner.plan(hole: 3..<3).isEmpty)
        #expect(PiecePlanner(sentences: []).plan(hole: 0..<10).isEmpty)
    }

    @Test func cappedModeUsesTheSmallerOfCapAndRequestSize() {
        let planner = PiecePlanner(sentences: syntheticSentences(Array(repeating: 30, count: 8)), requestSize: 100)
        #expect(planner.plan(hole: 0..<8, mode: .capped(maxCharacters: 80)).map(\.characterCount) == [60, 60, 60, 60])
        #expect(planner.plan(hole: 0..<8, mode: .capped(maxCharacters: 5000)) == planner.plan(hole: 0..<8))
        #expect(planner.plan(hole: 0..<8, mode: .capped(maxCharacters: 0)).map(\.characterCount) == Array(repeating: 30, count: 8))
    }

    // MARK: - TTS text

    @Test func ttsTextJoinsSentencesAndParagraphs() {
        let text = "你好。再见！\nHello world. Next one. “Quoted.” “Again.” He left.” Then came 中文。接着说。\n最后一段。"
        let sentences = ttsSentences(for: text, splitter: SentenceSplitter(maxSentenceLength: 150, minFragmentLength: 0))
        let piece = PiecePlanner(sentences: sentences, requestSize: 1000).plan(hole: 0..<sentences.count)
        #expect(piece.count == 1)
        #expect(piece[0].ttsText == "你好。再见！\nHello world. Next one. “Quoted.”“Again.” He left.” Then came 中文。接着说。\n最后一段。")
    }

    @Test func spaceIsOnlyRestoredBetweenSpaceDelimitedScripts() {
        #expect(PiecePlanner.needsSpace(between: "Hello world.", and: "Next one."))
        #expect(PiecePlanner.needsSpace(between: "He left.”", and: "Then"))
        #expect(PiecePlanner.needsSpace(between: "Wait...", and: "“What?”"))
        #expect(!PiecePlanner.needsSpace(between: "你好。", and: "再见。"))
        #expect(!PiecePlanner.needsSpace(between: "end.", and: "你好"))
        #expect(!PiecePlanner.needsSpace(between: "你好。", and: "Hello"))
        #expect(!PiecePlanner.needsSpace(between: "“Quoted.”", and: "“Again.”"))
        #expect(!PiecePlanner.needsSpace(between: "", and: "x"))
    }

    // MARK: - Latency model
    // (The cold-start tests that pinned "one ramp, all requested at once" were replaced by
    // SeekBuyingTests: PLAN 6.2 draft 6 buys one piece at a time, in proportion to the stay.)

    @Test func firstPieceStopsAfterOnePiece() {
        let planner = PiecePlanner(sentences: syntheticSentences([30, 30, 30, 30], paragraphs: [0, 0, 0, 1]))
        // Starts exactly at the hole, even mid-paragraph, and is the first piece of the full plan.
        let piece = planner.firstPiece(in: 1..<4, maxCharacters: 60)
        #expect(piece?.sentenceRange == 1..<3)
        #expect(piece?.utf16Range.lowerBound == planner.sentences[1].sentence.range.lowerBound)
        #expect(piece?.sizeLimit == 60)
        #expect(piece == planner.plan(hole: 1..<4, mode: .capped(maxCharacters: 60)).first)
        // At least one sentence, however small the limit.
        let long = PiecePlanner(sentences: syntheticSentences([140, 20, 20]))
        #expect(long.firstPiece(in: 0..<3, maxCharacters: 60)?.sentenceRange == 0..<1)
        #expect(long.firstPiece(in: 0..<3, maxCharacters: 0)?.characterCount == 140)
        #expect(long.firstPiece(in: 3..<3, maxCharacters: 60) == nil)
        #expect(PiecePlanner(sentences: syntheticSentences([10], skipped: [0])).firstPiece(in: 0..<1, maxCharacters: 60) == nil)
    }

    /// A short sentence in front of a long one: the first piece after a seek takes both.
    @Test func aFirstPieceUnderItsMinimumTakesTheNextSentenceToo() {
        let planner = PiecePlanner(sentences: syntheticSentences([8, 136, 20, 20]), requestSize: 300)
        #expect(planner.firstPiece(in: 0..<4, maxCharacters: 60)?.characterCount == 8)
        let filled = planner.firstPiece(in: 0..<4, maxCharacters: 60, minimumCharacters: 30)
        #expect(filled?.sentenceRange == 0..<2)
        #expect(filled?.characterCount == 144)
        #expect(filled?.sizeLimit == 60)
        // Not above the caller's hard limit, and never above the request size.
        #expect(planner.firstPiece(in: 0..<4, maxCharacters: 60, minimumCharacters: 30, hardLimit: 80)?.characterCount == 8)
        #expect(PiecePlanner(sentences: planner.sentences, requestSize: 100)
            .firstPiece(in: 0..<4, maxCharacters: 60, minimumCharacters: 30)?.characterCount == 8)
        // At or above the minimum nothing changes.
        let enough = PiecePlanner(sentences: syntheticSentences([30, 136, 20]), requestSize: 300)
        #expect(enough.firstPiece(in: 0..<3, maxCharacters: 60, minimumCharacters: 30)?.sentenceRange == 0..<1)
        // The end of the hole ends the piece.
        #expect(planner.firstPiece(in: 0..<1, maxCharacters: 60, minimumCharacters: 30)?.sentenceRange == 0..<1)
        // Skipped sentences ride along.
        let gaps = PiecePlanner(sentences: syntheticSentences([8, 9, 136, 9, 20], skipped: [1, 3]), requestSize: 300)
        #expect(gaps.firstPiece(in: 0..<5, maxCharacters: 60, minimumCharacters: 30)?.sentenceRange == 0..<4)
    }

    /// Decision 121: what a piece records is persisted, so it is in the stored text, whatever
    /// the text replacements make of the shown text.
    @Test func piecesRecordStoredRanges() throws {
        var rng = SplitMix64(seed: 118)
        let body = randomChapterText(paragraphs: 40, using: &rng)
        let text = "张三慢慢地走进了那间屋子。\n求收藏！求打赏！\n" + body
        let plain = ttsSentences(for: text)
        let rules = [
            ReplacementRule(pattern: "张三", replacement: "张三丰道长", scope: .displayAndTTS),
            ReplacementRule(pattern: "^求收藏.*$", replacement: "", isRegex: true, scope: .displayAndTTS),
        ]
        let (chapter, sentences) = shownSentences(for: text, rules: rules)
        // The first sentence grew by three units, and the second paragraph (8 units and its
        // line break) is gone with its sentences.
        #expect(chapter.content.text.utf16.count == text.utf16.count + 3 - 9)
        let gone = plain.filter { $0.sentence.paragraphIndex == 1 }.count
        #expect(gone >= 1 && plain[0].sentence.paragraphIndex == 0 && plain[1].sentence.paragraphIndex == 1)
        #expect(sentences.count == plain.count - gone)
        #expect(zip(sentences.dropFirst(), plain.dropFirst(1 + gone)).allSatisfy {
            $0.sentence.range != $1.sentence.range && $0.storedRange == $1.sentence.range && $0.hash == $1.hash
        })
        #expect(sentences[0].storedRange == plain[0].sentence.range)
        #expect(sentences[0].hash != plain[0].hash)

        let planner = PiecePlanner(sentences: sentences, requestSize: 300)
        let pieces = planner.plan(hole: 0..<sentences.count)
        #expect(pieces.count > 3)
        checkPartition(pieces, hole: 0..<sentences.count, planner: planner)
        // The first piece starts at the start of the stored chapter and reaches over the
        // deleted paragraph; the last ends where the stored chapter does.
        #expect(pieces[0].utf16Range.lowerBound == 0)
        #expect(pieces[0].utf16Range.upperBound == sentences[pieces[0].sentenceRange.upperBound - 1].storedRange.upperBound)
        #expect(try #require(pieces.last).utf16Range.upperBound == text.utf16.count)
        // Apart from the changed first sentence, the entries are those the chapter has
        // without any rule: same stored ranges, same hashes.
        let entries = pieces.flatMap(\.sentences)
        let plainEntries = plain.filter { $0.sentence.paragraphIndex != 1 }.compactMap { sentence in
            sentence.hash.map { StoredPiece.SentenceEntry(utf16Range: sentence.sentence.range, hash: $0) }
        }
        #expect(Array(entries.dropFirst()) == Array(plainEntries.dropFirst()))
        #expect(entries[0].utf16Range == plainEntries[0].utf16Range)
        #expect(entries[0].hash != plainEntries[0].hash)
        // The same holds for one piece planned alone.
        let first = try #require(planner.firstPiece(in: 1..<sentences.count, maxCharacters: 80))
        #expect(first.utf16Range.lowerBound == sentences[1].storedRange.lowerBound)
        #expect(first.sentences.first?.utf16Range == sentences[1].storedRange)
    }

    @Test func latencyModelArithmetic() {
        let model = LatencyModel(fixed: 1, perCharacter: 0.01)
        #expect(model.expectedFinish(characters: 300) == 4)
        #expect(model.maxCharacters(within: 4.005) == 300)
        #expect(model.maxCharacters(within: 0.5) == 0)
        #expect(model.maxCharacters(within: 1) == 0)
        #expect(LatencyModel(fixed: 1, perCharacter: 0).maxCharacters(within: 2) == Int.max)
        // One planning figure: the default is the seed.
        #expect(LatencyModel() == LatencyModel.seed)
        // The seed measured in docs/spikes/azure-measurements.md: 0.5 s + 10 ms per character.
        #expect(LatencyModel.seed == LatencyModel(fixed: 0.5, perCharacter: 0.010))
        #expect(abs(LatencyModel.seed.expectedFinish(characters: 80) - 1.3) < 1e-9)
        #expect(abs(LatencyModel.seed.expectedFinish(characters: 1000) - 10.5) < 1e-9)
        // 0.200 s of audio per character plus about 0.84 s per request.
        #expect(AudioLengthModel.seed == AudioLengthModel(perCharacter: 0.2, perRequest: 0.84))
        #expect(abs(AudioLengthModel.seed.expectedDuration(characters: 80) - 16.84) < 1e-9)
        #expect(AudioLengthModel(perCharacter: 0, perRequest: -1) == AudioLengthModel(perCharacter: 0.2, perRequest: 0))
        for characters in [0, 1, 60, 299, 1000] {
            let limit = model.maxCharacters(within: model.expectedFinish(characters: characters) + 1e-9)
            #expect(limit == characters)
        }
    }

    /// OpenAI takes at most 4,096 characters of `input`. At a request size of 4,096, a
    /// piece of short English sentences would pass it with the spaces between them; the
    /// planner counts those (and Unicode scalars) and stops in time.
    @Test func aPieceNeverSendsMoreThanTheLargestInput() {
        let text = Array(repeating: "I ran far.", count: 600).joined(separator: " ")
        let sentences = ttsSentences(for: text)
        let planner = PiecePlanner(sentences: sentences, requestSize: 4_096)
        let pieces = planner.plan(hole: 0..<sentences.count)
        #expect(pieces.count > 1)
        #expect(pieces.allSatisfy { $0.ttsText.unicodeScalars.count <= PiecePlanner.maxSentCharacters })
        #expect(pieces.first.map { $0.ttsText.unicodeScalars.count > 4_000 } == true)
        let first = planner.firstPiece(in: 0..<sentences.count, maxCharacters: 100, minimumCharacters: 4_096)
        #expect(first.map { $0.ttsText.unicodeScalars.count <= PiecePlanner.maxSentCharacters } == true)
        #expect(first.map { $0.ttsText.unicodeScalars.count > 4_000 } == true)
    }
}
