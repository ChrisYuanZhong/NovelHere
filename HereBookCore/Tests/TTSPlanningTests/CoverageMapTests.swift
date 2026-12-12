import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

@Suite struct CoverageMapTests {
    private func map(_ sentences: [TTSSentence], _ pieces: [StoredPiece]) -> CoverageMap {
        CoverageMap(chapterIndex: 0, fingerprint: testVoice, sentences: sentences, pieces: pieces)
    }

    /// Plans and "stores" everything that is still a hole.
    private func fill(
        _ sentences: [TTSSentence], existing: [StoredPiece] = [], requestSize: Int, mode: PlanningMode = .steady
    ) -> [StoredPiece] {
        let planner = PiecePlanner(sentences: sentences, requestSize: requestSize)
        return map(sentences, existing).holes(in: 0..<sentences.count)
            .flatMap { planner.plan(hole: $0, mode: mode) }
            .map { stored($0) }
    }

    // MARK: - Basics

    @Test func emptyStoreIsOneHole() {
        let sentences = syntheticSentences([10, 10, 10, 10])
        let coverage = map(sentences, [])
        #expect(coverage.holes(in: 0..<4) == [0..<4])
        #expect(coverage.holes(in: 1..<3) == [1..<3])
        #expect(coverage.holes(in: -5..<99) == [0..<4])
        #expect(coverage.piece(covering: 0) == nil)
        #expect(coverage.location(covering: 99) == nil)
        #expect(!coverage.isCovered(2))
        #expect(coverage.coveredDuration(from: 0) == 0)
    }

    @Test func holesSkipCoveredAndSkippedSentences() {
        // index:      0     1        2     3        4        5     6        7
        //             hole  skipped  hole  covered  skipped  hole  skipped  covered
        let sentences = syntheticSentences([10, 10, 10, 10, 10, 10, 10, 10], skipped: [1, 4, 6])
        let planner = PiecePlanner(sentences: sentences)
        let pieces = [3..<4, 7..<8].flatMap { planner.plan(hole: $0) }.map { stored($0) }
        let coverage = map(sentences, pieces)
        #expect(coverage.holes(in: 0..<8) == [0..<3, 5..<6])
        #expect(coverage.holes(in: 1..<5) == [2..<3])
        #expect(coverage.holes(in: 3..<5) == [])
        #expect(coverage.isCovered(3))
        #expect(!coverage.isCovered(4))     // skipped: neither covered nor a hole
    }

    @Test func onlySkippedSentencesMeansNoHoles() {
        let sentences = syntheticSentences([10, 10], skipped: [0, 1])
        #expect(map(sentences, []).holes(in: 0..<2) == [])
    }

    @Test func otherVoicesAndChaptersDoNotCover() {
        let sentences = syntheticSentences([10, 10, 10])
        let planned = PiecePlanner(sentences: sentences).plan(hole: 0..<3)
        let pieces = planned.map { stored($0, voice: otherVoice) } + planned.map { stored($0, chapter: 1) }
        let coverage = map(sentences, pieces)
        #expect(coverage.pieces.isEmpty)
        #expect(coverage.holes(in: 0..<3) == [0..<3])
        let other = CoverageMap(chapterIndex: 0, fingerprint: otherVoice, sentences: sentences, pieces: pieces)
        #expect(other.holes(in: 0..<3) == [])
    }

    // MARK: - What does not invalidate audio

    @Test(arguments: [50, 137, 300, 700, 1000])
    func changingTheRequestSizeInvalidatesNothing(newSize: Int) {
        var rng = SplitMix64(seed: 11)
        let text = randomChapterText(paragraphs: 60, using: &rng)
        let sentences = ttsSentences(for: text)
        let pieces = fill(sentences, requestSize: 300)
        let coverage = map(sentences, pieces)

        #expect(coverage.holes(in: 0..<sentences.count) == [])
        #expect(fill(sentences, existing: pieces, requestSize: newSize).isEmpty)
        #expect(coverage.invalidated(by: sentences) == [])
        #expect(coverage.invalidatedDuration(by: sentences) == 0)
        #expect(coverage.orphanedPieceIDs == [])
        for index in sentences.indices where !sentences[index].isSkipped {
            #expect(coverage.isCovered(index))
        }
    }

    /// PLAN 6.2: the splitter does not invalidate audio. A piece is re-described in the new
    /// sentences; only a sentence that now reaches across the end of a piece cannot be served.
    @Test func resplittingInvalidatesNothingInsideAPiece() {
        var rng = SplitMix64(seed: 23)
        let text = randomChapterText(paragraphs: 80, using: &rng)
        let before = ttsSentences(for: text, splitter: SentenceSplitter(maxSentenceLength: 150, minFragmentLength: 8))
        let pieces = fill(before, requestSize: 300)
        let stored = map(before, pieces)
        let oldRanges = Set(before.filter { !$0.isSkipped }.map(\.sentence.range))

        for splitter in [SentenceSplitter(maxSentenceLength: 40, minFragmentLength: 8),
                         SentenceSplitter(maxSentenceLength: 150, minFragmentLength: 20),
                         SentenceSplitter(maxSentenceLength: 60, minFragmentLength: 8),
                         SentenceSplitter(maxSentenceLength: 25, minFragmentLength: 2)] {
            let after = ttsSentences(for: text, splitter: splitter)
            let coverage = map(after, pieces)
            var moved = 0
            var straddling = 0
            for (index, sentence) in after.enumerated() where !sentence.isSkipped {
                let range = sentence.sentence.range
                if !oldRanges.contains(range) { moved += 1 }
                let insideOnePiece = pieces.contains { $0.utf16Range.lowerBound <= range.lowerBound && range.upperBound <= $0.utf16Range.upperBound }
                #expect(coverage.isCovered(index) == insideOnePiece, "sentence \(index) \(range)")
                if !insideOnePiece { straddling += 1 }
            }
            // The parameters really did move boundaries.
            #expect(moved > 10)
            // At most one sentence per joint between two pieces is lost, and no piece dies.
            #expect(straddling < pieces.count)
            #expect(stored.invalidated(by: after) == [])
            #expect(coverage.orphanedPieceIDs == [])
            // A sentence over a joint is at most 150 units (30 s here) of audio on its two sides.
            #expect(stored.invalidatedDuration(by: after) <= 1e-9 + Double(straddling) * 30)
            // Re-described pieces keep their identity and audio.
            #expect(coverage.pieces.map(\.id) == pieces.map(\.id))
            #expect(coverage.pieces.map(\.duration) == pieces.map(\.duration))
        }

        // One piece for the whole chapter has no joints: nothing at all is lost.
        let short = randomChapterText(paragraphs: 8, using: &rng)
        let shortBefore = ttsSentences(for: short)
        let whole = fill(shortBefore, requestSize: 1000)
        #expect(whole.count == 1)
        for splitter in [SentenceSplitter(maxSentenceLength: 40, minFragmentLength: 8),
                         SentenceSplitter(maxSentenceLength: 150, minFragmentLength: 20)] {
            let after = ttsSentences(for: short, splitter: splitter)
            #expect(after.map(\.sentence.range) != shortBefore.map(\.sentence.range))
            #expect(map(after, whole).holes(in: 0..<after.count) == [])
            #expect(map(shortBefore, whole).invalidatedDuration(by: after) < 1e-9)
        }
    }

    @Test func aResplitPieceKeepsKnownOffsetsAndMarksNewBoundariesAsNotEnterable() throws {
        // Old split: [甲乙丙丁，戊己庚辛。] [壬癸。] [子丑寅卯。]   New split: the first is cut at
        // the comma, the last two are merged.
        let text = "甲乙丙丁，戊己庚辛。壬癸。子丑寅卯。"
        func sentences(_ lengths: [Int]) -> [TTSSentence] {
            var offset = 0
            let units = Array(text.utf16)
            return lengths.map { length in
                defer { offset += length }
                return TTSSentence(
                    sentence: Sentence(range: offset..<offset + length, paragraphIndex: 0),
                    ttsText: String(decoding: units[offset..<offset + length], as: UTF16.self))
            }
        }
        let old = sentences([10, 3, 5])
        var piece = stored(PiecePlanner(sentences: old, requestSize: 1000).plan(hole: 0..<3)[0])
        piece.duration = 9
        piece.sentenceOffsets = [0, 5, 6.5].map { StoredPiece.SentenceOffset(time: $0, confidence: 0.9) }

        let new = sentences([5, 5, 8])
        let coverage = map(new, [piece])
        #expect(coverage.holes(in: 0..<3) == [])
        let described = try #require(coverage.piece(covering: 0))
        #expect(described.id == piece.id)
        #expect(described.sentences == new.map { StoredPiece.SentenceEntry(utf16Range: $0.sentence.range, hash: $0.hash!) })
        let offsets = try #require(described.sentenceOffsets)
        #expect(offsets.map(\.time) == [0, 2.5, 5])
        #expect(offsets.map(\.confidence) == [0.9, 0, 0.9])
        #expect(coverage.location(covering: 0) == CoverageMap.Location(pieceID: piece.id, entryIndex: 0, runLength: 3))
        #expect(abs(coverage.coveredDuration(from: 0) - 9) < 1e-9)
        #expect(piece.resplit(onto: new) == described)
        #expect(piece.resplit(onto: old) == nil)
        #expect(map(old, [piece]).invalidatedDuration(by: new) < 1e-9)

        // Other text at the same offsets is not the same audio.
        var changed = new
        changed[1] = TTSSentence(sentence: new[1].sentence, ttsText: "戊己庚申。")
        let partly = map(changed, [piece])
        #expect(partly.holes(in: 0..<3) == [0..<2])
        #expect(partly.isCovered(2))
    }

    /// An app update re-reads pieces from the database; nothing else of the app is in the key.
    @Test func piecesSurviveAPersistenceRoundTrip() throws {
        var rng = SplitMix64(seed: 5)
        let text = randomChapterText(paragraphs: 30, using: &rng)
        let sentences = ttsSentences(for: text)
        var pieces = fill(sentences, requestSize: 300)
        pieces[0].sentenceOffsets = pieces[0].sentences.indices.map {
            StoredPiece.SentenceOffset(time: Double($0), confidence: 0.9)
        }
        pieces[0].lastPlayed = testDate.addingTimeInterval(60)
        let reloaded = try JSONDecoder().decode([StoredPiece].self, from: JSONEncoder().encode(pieces))
        #expect(reloaded == pieces)
        #expect(map(sentences, reloaded).holes(in: 0..<sentences.count) == [])
    }

    // MARK: - Overlap

    @Test func overlappingPiecesNeverPlanACoveredSentenceAgain() throws {
        var rng = SplitMix64(seed: 99)
        for _ in 0..<20 {
            let text = randomChapterText(paragraphs: 50, using: &rng)
            let sentences = ttsSentences(for: text)
            let planner = PiecePlanner(sentences: sentences, requestSize: 300)
            let spoken = spokenIndices(sentences, in: 0..<sentences.count)

            // Cold start in the middle (first piece, then a second one), then a small piece
            // after trouble, then a bulk download of the whole chapter.
            let seekTarget = spoken[spoken.count / 2]
            let seekHole = seekTarget..<min(seekTarget + 12, sentences.count)
            let first = try #require(planner.firstPiece(in: seekHole, maxCharacters: 84))
            var pieces = [stored(first)]
            if let second = planner.firstPiece(in: first.sentenceRange.upperBound..<seekHole.upperBound, maxCharacters: 225) {
                pieces.append(stored(second))
            }
            let troubleHole = map(sentences, pieces).holes(in: 0..<sentences.count)[0]
            pieces += [planner.firstPiece(in: troubleHole, maxCharacters: 80)].compactMap { $0 }.map { stored($0) }

            let bulk = map(sentences, pieces).holes(in: 0..<sentences.count)
                .flatMap { planner.plan(hole: $0) }
            let alreadyStored = Set(pieces.flatMap(\.sentences))
            for piece in bulk {
                #expect(alreadyStored.isDisjoint(with: piece.sentences))
            }
            pieces += bulk.map { stored($0) }

            // Every spoken sentence was bought exactly once.
            let bought = pieces.flatMap(\.sentences)
            #expect(bought.count == spoken.count)
            #expect(Set(bought).count == spoken.count)
            #expect(map(sentences, pieces).holes(in: 0..<sentences.count) == [])
        }
    }

    @Test func aBulkPieceOverAColdStartPieceLeavesNoHoleAndPrefersTheLongerRun() {
        let sentences = syntheticSentences(Array(repeating: 10, count: 20))
        let planner = PiecePlanner(sentences: sentences, requestSize: 1000)
        let coldStart = stored(planner.plan(hole: 5..<7)[0])
        let bulk = stored(planner.plan(hole: 0..<20)[0])
        let coverage = map(sentences, [coldStart, bulk])

        #expect(coverage.holes(in: 0..<20) == [])
        // Sentence 5 is in both; the bulk piece keeps going for 15 sentences.
        #expect(coverage.location(covering: 5) == CoverageMap.Location(pieceID: bulk.id, entryIndex: 5, runLength: 15))
        #expect(coverage.piece(covering: 6)?.id == bulk.id)
        #expect(coverage.location(covering: 0)?.runLength == 20)

        // Once sentence 6 of the chapter changes, the bulk piece only reaches to 5: the cold-start
        // piece cannot help with 6 either, so both give a run of 1 and the earlier entry wins.
        var edited = sentences
        edited[6] = TTSSentence(sentence: sentences[6].sentence, ttsText: "改过了。", characterCount: 10)
        let after = map(edited, [coldStart, bulk])
        #expect(after.location(covering: 5) == CoverageMap.Location(pieceID: coldStart.id, entryIndex: 0, runLength: 1))
        #expect(after.location(covering: 4)?.runLength == 2)
        #expect(after.location(covering: 7) == CoverageMap.Location(pieceID: bulk.id, entryIndex: 7, runLength: 13))
        #expect(after.holes(in: 0..<20) == [6..<7])
    }

    // MARK: - What does invalidate audio

    @Test func editingOneSentenceUncoversOnlyThatSentence() {
        var rng = SplitMix64(seed: 7)
        let text = randomChapterText(paragraphs: 40, using: &rng)
        let sentences = ttsSentences(for: text)
        let pieces = fill(sentences, requestSize: 300)
        let coverage = map(sentences, pieces)
        let spoken = spokenIndices(sentences, in: 0..<sentences.count)

        for target in [spoken[0], spoken[spoken.count / 3], spoken[spoken.count - 1]] {
            var edited = sentences
            edited[target] = TTSSentence(sentence: sentences[target].sentence, ttsText: sentences[target].ttsText + "改")
            let after = map(edited, pieces)
            #expect(after.holes(in: 0..<edited.count) == [target..<target + 1])
            for index in spoken {
                #expect(after.isCovered(index) == (index != target))
            }

            // The same change, asked in advance.
            let owner = coverage.piece(covering: target)!
            let orphaned = coverage.invalidated(by: edited)
            #expect(orphaned == (owner.sentences.count == 1 ? [owner.id] : []))
            let lost = coverage.invalidatedDuration(by: edited)
            #expect(abs(lost - coverage.duration(ofSentence: target)!) < 1e-9)
            #expect(lost > 0)
        }
    }

    @Test func aRuleChangeThatTouchesAWholePieceOrphansIt() {
        let sentences = syntheticSentences([10, 10, 10, 10])
        let planner = PiecePlanner(sentences: sentences, requestSize: 1000)
        let first = stored(planner.plan(hole: 0..<2)[0])
        let second = stored(planner.plan(hole: 2..<4)[0])
        let coverage = map(sentences, [first, second])

        // The change, asked in advance with the sentences as they would be.
        var edited = sentences
        edited[0] = TTSSentence(sentence: sentences[0].sentence, ttsText: "新的一", characterCount: 10)
        #expect(coverage.invalidated(by: edited) == [])
        #expect(abs(coverage.invalidatedDuration(by: edited) - first.duration / 2) < 1e-9)
        edited[1] = TTSSentence(sentence: sentences[1].sentence, ttsText: "", characterCount: 10)   // now skipped
        #expect(coverage.invalidated(by: edited) == [first.id])
        #expect(abs(coverage.invalidatedDuration(by: edited) - first.duration) < 1e-9)
        #expect(coverage.invalidated(by: sentences) == [])

        // After the change, the piece is an orphan.
        let after = map(edited, [first, second])
        #expect(after.orphanedPieceIDs == [first.id])
        #expect(after.holes(in: 0..<4) == [0..<1])
    }

    @Test func aMovedSentenceKeepsItsAudio() {
        // Same text, shifted by an edit earlier in the chapter: the audio is still right.
        let sentences = syntheticSentences([10, 10])
        let pieces = PiecePlanner(sentences: sentences).plan(hole: 0..<2).map { stored($0) }
        let moved = sentences.map {
            TTSSentence(
                sentence: Sentence(range: $0.sentence.range.lowerBound + 1..<$0.sentence.range.upperBound + 1, paragraphIndex: 0),
                ttsText: $0.ttsText, characterCount: 10
            )
        }
        let coverage = map(moved, pieces)
        #expect(coverage.holes(in: 0..<2) == [])
        #expect(coverage.location(covering: 0) == CoverageMap.Location(pieceID: pieces[0].id, entryIndex: 0, runLength: 2))
        #expect(coverage.orphanedPieceIDs == [])
        #expect(map(sentences, pieces).invalidated(by: moved) == [])
        #expect(map(sentences, pieces).invalidatedDuration(by: moved) == 0)
    }

    /// The reviewers' case: one "显示 + 朗读" replacement of another length near the start of a
    /// chapter moves every later sentence. Only the sentence whose text changed is re-bought,
    /// and the warning shown before the change says so.
    @Test func aDisplayRuleThatShiftsTheChapterInvalidatesOnlyTheSentenceItChanges() throws {
        var rng = SplitMix64(seed: 41)
        let body = randomChapterText(paragraphs: 120, using: &rng)
        let text = "张三走进了那间屋子，四下看了看。\n" + body
        let before = ttsSentences(for: text)
        let pieces = fill(before, requestSize: 300)
        #expect(pieces.count > 5)
        let stored = map(before, pieces)
        #expect(stored.holes(in: 0..<before.count) == [])

        let rule = ReplacementRule(pattern: "张三", replacement: "张三丰", scope: .displayAndTTS)
        let pipeline = TTSTextPipeline(rules: [rule])
        let newText = pipeline.displayText(for: text)
        #expect(newText.utf16.count == text.utf16.count + 1)
        let after = pipeline.prepare(SentenceSplitter().sentences(in: newText), in: newText)
        #expect(after.count == before.count)
        // Every sentence but the first has moved.
        #expect(zip(before, after).dropFirst().allSatisfy { $0.sentence.range != $1.sentence.range && $0.hash == $1.hash })

        let coverage = map(after, pieces)
        #expect(coverage.holes(in: 0..<after.count) == [0..<1])
        #expect(coverage.orphanedPieceIDs == [])
        // The warning is truthful: one sentence's audio, no dead piece.
        #expect(stored.invalidated(by: after) == [])
        let lost = stored.invalidatedDuration(by: after)
        #expect(abs(lost - (try #require(stored.duration(ofSentence: 0)))) < 1e-9)
        #expect(lost < pieces.reduce(0) { $0 + $1.duration } / 100)
        // Runs are intact: playback keeps reading each piece through.
        for piece in pieces.dropFirst() {
            let first = try #require(after.firstIndex { $0.hash == piece.sentences[0].hash })
            #expect(coverage.location(covering: first) == CoverageMap.Location(pieceID: piece.id, entryIndex: 0, runLength: piece.sentences.count))
        }
    }

    @Test func repeatedTextIsServedByTheEntryMadeForIt() {
        // 0: 好。 1: A 2: 好。 3: B 4: 好。   Only 2...3 were bought.
        func sentence(_ index: Int, _ text: String, shift: Int = 0) -> TTSSentence {
            TTSSentence(sentence: Sentence(range: index * 10 + shift..<index * 10 + 10 + shift, paragraphIndex: 0), ttsText: text, characterCount: 10)
        }
        let texts = ["好。", "他点了点头。", "好。", "她也点了点头。", "好。"]
        let sentences = texts.enumerated().map { sentence($0, $1) }
        let piece = stored(PiecePlanner(sentences: sentences, requestSize: 1000).plan(hole: 2..<4)[0])
        let coverage = map(sentences, [piece])
        // One entry is one stretch of audio: it does not also cover the other 好。
        #expect(coverage.holes(in: 0..<5) == [0..<2, 4..<5])
        #expect(coverage.location(covering: 2) == CoverageMap.Location(pieceID: piece.id, entryIndex: 0, runLength: 2))

        // Shifted by 3 units: the neighbor decides which 好。 it is, not the distance.
        let moved = texts.enumerated().map { sentence($0, $1, shift: 13) }
        #expect(map(moved, [piece]).holes(in: 0..<5) == [0..<2, 4..<5])

        // A piece holding the same text twice serves both places.
        let both = stored(PiecePlanner(sentences: sentences, requestSize: 1000).plan(hole: 0..<5)[0])
        let full = map(moved, [both])
        #expect(full.holes(in: 0..<5) == [])
        #expect((0..<5).map { full.location(covering: $0)?.entryIndex } == [0, 1, 2, 3, 4])
        #expect(full.location(covering: 0)?.runLength == 5)
    }

    /// Decision 121: an entry's recorded range is in the stored text, and so is what it is
    /// compared with. A text replacement earlier in the chapter moves the shown text under
    /// every later sentence; the recorded ranges stay exact, so among sentences of the same
    /// text the entry still goes to the one it was made for.
    @Test func aPieceWrittenUnderOtherTextRulesStillClaimsItsSentenceExactly() throws {
        // Four sentences speak the same text; each was bought alone, so no neighbor decides.
        let text = "张三看了看他们几个人。\n好的，就这样办吧。\n李四点了点头没说话。\n好的，就这样办吧。\n王五也跟着点了点头。\n好的，就这样办吧。\n赵六什么都没有说。\n好的，就这样办吧。"
        let before = ttsSentences(for: text)
        let repeated = before.indices.filter { before[$0].ttsText == "好的，就这样办吧。" }
        #expect(repeated == [1, 3, 5, 7])
        let planner = PiecePlanner(sentences: before, requestSize: 1000)
        // Bought in another order than the text's, and not the first of them.
        let pieces = [5, 3, 7].map { stored(planner.plan(hole: $0..<$0 + 1)[0]) }
        #expect(map(before, pieces).holes(in: 0..<before.count) == [0..<3, 4..<5, 6..<7])

        // 张三 -> a longer name: every later sentence moves by 28 units, more than a sentence,
        // so that by shown offsets the piece made for sentence 3 would lie nearest to 5.
        let rule = ReplacementRule(pattern: "张三", replacement: "那个姓张的、排行第三、大家都叫他张三的年轻人，今天一早", scope: .displayAndTTS)
        let (chapter, after) = shownSentences(for: text, rules: [rule])
        let shift = chapter.content.text.utf16.count - text.utf16.count
        #expect(shift > 20)
        let again = try #require(after.indices.filter { after[$0].ttsText == "好的，就这样办吧。" } as [Int]?)
        #expect(again.count == 4)
        for (old, new) in zip(repeated, again) {
            #expect(after[new].storedRange == before[old].sentence.range)
            #expect(after[new].sentence.range.lowerBound == before[old].sentence.range.lowerBound + shift)
        }
        let coverage = map(after, pieces)
        #expect(coverage.location(covering: again[0]) == nil)
        #expect(coverage.location(covering: again[2])?.pieceID == pieces[0].id)
        #expect(coverage.location(covering: again[1])?.pieceID == pieces[1].id)
        #expect(coverage.location(covering: again[3])?.pieceID == pieces[2].id)
        #expect(coverage.orphanedPieceIDs == [])

        // New pieces made under the rule record stored ranges as well, so they serve the
        // same sentences once the rule is turned off again.
        let under = PiecePlanner(sentences: after, requestSize: 1000)
        let bought = stored(under.plan(hole: again[0]..<again[0] + 1)[0])
        #expect(bought.utf16Range == before[1].sentence.range)
        let restored = map(before, pieces + [bought])
        #expect(restored.location(covering: 1)?.pieceID == bought.id)
        #expect(restored.holes(in: 0..<before.count) == [0..<1, 2..<3, 4..<5, 6..<7])
    }

    /// Sentences written by one replacement share its stored stretch; a piece over them is
    /// found again by its hashes, and resplitting leaves it alone.
    @Test func sentencesInsideOneReplacementAreCoveredByTheirHashes() {
        let text = "序言就写在这里了。甲\n后面还有一段正文。"
        let rule = ReplacementRule(pattern: "甲", replacement: "他来了又走了，走了又回来。他又回来了，回来了又走了。", scope: .displayAndTTS)
        let (chapter, sentences) = shownSentences(for: text, rules: [rule])
        let edit = chapter.offsets.edits[0]
        let written = sentences.indices.filter { edit.shown.contains(sentences[$0].sentence.range.lowerBound) }
        #expect(written.count >= 2)
        #expect(written.allSatisfy { sentences[$0].storedRange == edit.stored })
        let pieces = fill(sentences, requestSize: 1000)
        let coverage = map(sentences, pieces)
        #expect(coverage.holes(in: 0..<sentences.count) == [])
        #expect(coverage.orphanedPieceIDs == [])
        #expect(pieces.allSatisfy { $0.resplit(onto: sentences) == nil })
        #expect(pieces[0].utf16Range == 0..<text.utf16.count)
    }

    // MARK: - Durations

    /// ENG-4 (decision 121): a piece that could not be aligned shares its duration out by
    /// what each sentence says, not by the length of its stored range, which counts the text
    /// a rule deleted.
    @Test func anUnalignedPieceIsSharedOutByWhatIsSpoken() throws {
        let ad = String(repeating: "广告", count: 150)
        let text = "他推开了那扇沉重的门。雨\(ad)还在不停地下着呢。天色渐渐暗了下来。"
        let rule = ReplacementRule(pattern: "(广告)+", replacement: "", isRegex: true, scope: .displayAndTTS)
        let (_, sentences) = shownSentences(for: text, rules: [rule])
        #expect(sentences.count == 3)
        #expect(sentences[1].storedRange.count > 300)
        let pieces = fill(sentences, requestSize: 1000)
        #expect(pieces.count == 1 && pieces[0].sentenceOffsets == nil)
        let piece = pieces[0]
        let characters = sentences.map(\.characterCount)
        let total = Double(characters.reduce(0, +))
        let coverage = map(sentences, pieces)
        for index in sentences.indices {
            let expected = piece.duration * Double(characters[index]) / total
            #expect(abs(try #require(coverage.duration(ofSentence: index)) - expected) < 1e-9)
        }
        #expect(abs(coverage.coveredDuration(from: 0) - piece.duration) < 1e-9)
        let shared = try #require(coverage.entryDurations(ofPiece: piece.id))
        #expect(shared == piece.entryDurations(weights: characters))
        #expect(abs(shared.reduce(0, +) - piece.duration) < 1e-9)
        #expect(coverage.entryDurations(ofPiece: UUID()) == nil)

        // The weights by themselves; ones that do not fit the entries are not used.
        #expect(piece.entryDurations(weights: [1, 1, 2]).map { ($0 / piece.duration * 4).rounded() } == [1, 1, 2])
        #expect(abs(piece.duration(ofEntry: 2, weights: [1, 1, 2]) - piece.duration / 2) < 1e-9)
        #expect(piece.entryDurations(weights: [1, 2]) == piece.entryDurations())
        #expect(piece.entryDurations(weights: [0, 0, 0]) == piece.entryDurations())
        #expect(piece.entryDurations(weights: [1, -1, 2]) == piece.entryDurations())
        #expect(piece.duration(ofEntry: 3, weights: [1, 1, 2]) == 0)
        // An entry whose sentence is no longer in the chapter weighs its stored length, as
        // every entry of a stale piece does.
        let others = syntheticSentences([10, 30, 20])
        #expect(map(others, pieces).entryDurations(ofPiece: piece.id) == piece.entryDurations())
        // Aligned offsets go before any weight.
        var aligned = piece
        aligned.sentenceOffsets = [0, 1, 2].map { StoredPiece.SentenceOffset(time: $0, confidence: 1) }
        #expect(map(sentences, [aligned]).entryDurations(ofPiece: piece.id) == aligned.entryDurations())
        #expect(aligned.entryDurations(weights: [5, 1, 1]) == aligned.entryDurations())
    }

    @Test func coveredDurationUsesProportionsThenStoredOffsets() {
        // 0: 10   1: 30   2: skipped   3: 20   4: hole   5: 10 (covered, after the hole)
        let sentences = syntheticSentences([10, 30, 5, 20, 10, 10], skipped: [2])
        let planner = PiecePlanner(sentences: sentences, requestSize: 1000)
        var piece = stored(planner.plan(hole: 0..<4)[0])        // 60 characters -> 12 s
        let tail = stored(planner.plan(hole: 5..<6)[0])
        #expect(abs(piece.duration - 12) < 1e-9)

        var coverage = map(sentences, [piece, tail])
        #expect(abs(coverage.duration(ofSentence: 0)! - 2) < 1e-9)
        #expect(abs(coverage.duration(ofSentence: 1)! - 6) < 1e-9)
        #expect(coverage.duration(ofSentence: 2) == 0)
        #expect(coverage.duration(ofSentence: 4) == nil)
        #expect(abs(coverage.coveredDuration(from: 0) - 12) < 1e-9)
        #expect(abs(coverage.coveredDuration(from: 1) - 10) < 1e-9)
        #expect(abs(coverage.coveredDuration(from: 2) - 4) < 1e-9)
        #expect(coverage.coveredDuration(from: 4) == 0)             // stops at the hole
        #expect(abs(coverage.coveredDuration(from: 5) - 2) < 1e-9)
        #expect(coverage.coveredDuration(from: 6) == 0)

        // Aligned: 0 starts at 0 s, 1 at 1.5 s, 3 at 9 s.
        piece.sentenceOffsets = [0, 1.5, 9].map { StoredPiece.SentenceOffset(time: $0, confidence: 1) }
        coverage = map(sentences, [piece, tail])
        #expect(abs(coverage.duration(ofSentence: 0)! - 1.5) < 1e-9)
        #expect(abs(coverage.duration(ofSentence: 1)! - 7.5) < 1e-9)
        #expect(abs(coverage.duration(ofSentence: 3)! - 3) < 1e-9)
        #expect(abs(coverage.coveredDuration(from: 1) - 10.5) < 1e-9)
    }

    @Test func lastUsedFallsBackToCreation() {
        var piece = stored(PiecePlanner(sentences: syntheticSentences([10])).plan(hole: 0..<1)[0])
        #expect(piece.lastUsed == testDate)
        piece.lastPlayed = testDate.addingTimeInterval(5)
        #expect(piece.lastUsed == testDate.addingTimeInterval(5))
    }
}
