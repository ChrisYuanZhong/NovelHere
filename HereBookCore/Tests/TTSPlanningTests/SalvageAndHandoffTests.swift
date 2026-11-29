import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

// PLAN 6.7 rule 5 (salvage after a mid-transfer drop) and the hand-off piece while the
// on-device voice plays.

@Suite struct SalvageTests {
    /// Stand-in for the provider's counter: Han and other wide characters count twice.
    private func billable(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + ($1.value >= 0x2E80 ? 2 : 1) }
    }

    private func map(_ sentences: [TTSSentence], _ pieces: [StoredPiece]) -> CoverageMap {
        CoverageMap(chapterIndex: 0, fingerprint: testVoice, sentences: sentences, pieces: pieces)
    }

    @Test func theReceivedPartIsKeptAndOnlyTheRestIsRequestedAgain() throws {
        let sentences = syntheticSentences(Array(repeating: 30, count: 10))
        let planner = PiecePlanner(sentences: sentences, requestSize: 300)
        let piece = planner.plan(hole: 0..<10)[0]
        #expect(piece.characterCount == 300)

        // The end of the third sentence (entry 2) was the last boundary found with confidence.
        let salvage = planner.salvage(piece, lastConfirmedEntry: 2)
        let kept = try #require(salvage.kept)
        let lost = try #require(salvage.lost)
        let retry = try #require(salvage.retry)
        #expect(salvage.original == piece)
        #expect(kept.sentenceRange == 0..<3)
        #expect(kept.sentences == Array(piece.sentences[..<3]))
        #expect(lost.sentenceRange == 3..<10)
        #expect(lost.sentences == Array(piece.sentences[3...]))
        #expect(salvage.remaining == 3..<10)
        #expect(salvage.lostCharacterCount == 210)
        #expect(kept.characterCount + lost.characterCount == piece.characterCount)
        // Rule 3: the retry is small (80), starts at the first sentence that was not received
        // and contains nothing that was.
        #expect(retry.sentenceRange == 3..<5)
        #expect(retry.characterCount == 60)
        #expect(retry.sizeLimit == 80)
        #expect(Set(retry.sentences).isDisjoint(with: kept.sentences))
    }

    @Test func theRetryIsNoLargerThanWhatWasDelivered() {
        let sentences = syntheticSentences(Array(repeating: 30, count: 10))
        let planner = PiecePlanner(sentences: sentences, requestSize: 300)
        let piece = planner.plan(hole: 0..<10)[0]
        // One sentence (30 characters) arrived: the retry is one sentence.
        #expect(planner.salvage(piece, lastConfirmedEntry: 0).retry?.sentenceRange == 1..<2)
        // Two (60): two fit.
        #expect(planner.salvage(piece, lastConfirmedEntry: 1).retry?.sentenceRange == 2..<4)
        // Seven (210): the rule-3 cap of 80 decides.
        #expect(planner.salvage(piece, lastConfirmedEntry: 6).retry?.sentenceRange == 7..<9)
        // A smaller cap from the caller.
        #expect(planner.salvage(piece, lastConfirmedEntry: 6, maxRetryCharacters: 40).retry?.sentenceRange == 7..<8)
        // The cap cannot be raised above 80.
        #expect(planner.salvage(piece, lastConfirmedEntry: 6, maxRetryCharacters: 500).retry?.characterCount == 60)
    }

    @Test func nothingConfirmedKeepsNothingAndEverythingConfirmedLosesNothing() {
        let sentences = syntheticSentences(Array(repeating: 30, count: 10))
        let planner = PiecePlanner(sentences: sentences, requestSize: 300)
        let piece = planner.plan(hole: 2..<8)[0]

        for index in [nil, -1, -7] as [Int?] {
            let none = planner.salvage(piece, lastConfirmedEntry: index)
            #expect(none.kept == nil)
            #expect(none.lost == piece)
            #expect(none.remaining == 2..<8)
            #expect(none.lostCharacterCount == 180)
            // Nothing arrived at all: one sentence.
            #expect(none.retry?.sentenceRange == 2..<3)
            #expect(none.storedPiece(bookID: "book", chapterIndex: 0, fingerprint: testVoice, duration: 0, byteCount: 0, createdAt: testDate) == nil)
        }
        for index in [5, 6, 99] {
            let all = planner.salvage(piece, lastConfirmedEntry: index)
            #expect(all.kept == piece)
            #expect(all.lost == nil)
            #expect(all.retry == nil)
            #expect(all.remaining == nil)
            #expect(all.lostCharacterCount == 0)
            #expect(all.lostBillable(billable) == 0)
        }
        // A piece that is not from this planner's chapter is left alone.
        let foreign = PiecePlanner(sentences: syntheticSentences(Array(repeating: 30, count: 30)), requestSize: 300).plan(hole: 20..<30)[0]
        let untouched = planner.salvage(foreign, lastConfirmedEntry: 3)
        #expect(untouched.kept == nil && untouched.lost == nil && untouched.retry == nil)
    }

    @Test func skippedSentencesStayWithTheSentenceBeforeThem() {
        //            0:skip  1:30  2:skip  3:30  4:30  5:skip
        let sentences = syntheticSentences([9, 30, 9, 30, 30, 9], skipped: [0, 2, 5])
        let planner = PiecePlanner(sentences: sentences, requestSize: 300)
        let piece = planner.plan(hole: 0..<6)[0]
        #expect(piece.sentences.count == 3)
        let salvage = planner.salvage(piece, lastConfirmedEntry: 0)
        #expect(salvage.kept?.sentenceRange == 0..<3)
        #expect(salvage.kept?.sentences.count == 1)
        #expect(salvage.lost?.sentenceRange == 3..<6)
        #expect(salvage.lost?.sentences.count == 2)
        #expect(salvage.retry?.sentenceRange == 3..<4)
    }

    /// The counted characters lost are those of the sentences not kept.
    @Test func lostCountedCharactersAreThoseOfTheSentencesNotKept() throws {
        let text = "天地玄黄，宇宙洪荒。日月盈昃，辰宿列张。寒来暑往，秋收冬藏。闰余成岁，律吕调阳。云腾致雨，露结为霜。"
        let sentences = ttsSentences(for: text)
        #expect(sentences.count == 5)
        let planner = PiecePlanner(sentences: sentences, requestSize: 300)
        let piece = planner.plan(hole: 0..<5)[0]
        #expect(billable(piece.ttsText) == 100)                      // 50 characters, all counted twice
        let salvage = planner.salvage(piece, lastConfirmedEntry: 1)
        #expect(salvage.keptBillable(billable) == 40)
        #expect(salvage.lostBillable(billable) == 60)
        #expect(salvage.lostBillable(billable) + salvage.keptBillable(billable) == billable(piece.ttsText))
        #expect(salvage.lost?.ttsText == "寒来暑往，秋收冬藏。闰余成岁，律吕调阳。云腾致雨，露结为霜。")
        #expect(salvage.lostCharacterCount == 30)
        #expect(planner.salvage(piece, lastConfirmedEntry: nil).lostBillable(billable) == 100)
    }

    /// CoverageMap accepts the partial piece: its sentences are covered, the rest is a hole.
    @Test func thePartialPieceIsStoredAndCoversOnlyWhatItHolds() throws {
        let sentences = syntheticSentences(Array(repeating: 30, count: 10))
        let planner = PiecePlanner(sentences: sentences, requestSize: 300)
        let piece = planner.plan(hole: 0..<10)[0]
        let salvage = planner.salvage(piece, lastConfirmedEntry: 3)
        let offsets = [0.0, 6.2, 12.1, 18.4].map { StoredPiece.SentenceOffset(time: $0, confidence: 0.9) }
        let partial = try #require(salvage.storedPiece(
            bookID: "book", chapterIndex: 0, fingerprint: testVoice, duration: 24.6,
            sentenceOffsets: offsets, byteCount: 147_600, createdAt: testDate))
        #expect(partial.sentences == Array(piece.sentences[..<4]))
        #expect(partial.utf16Range == sentences[0].sentence.range.lowerBound..<sentences[3].sentence.range.upperBound)
        #expect(partial.duration == 24.6)
        #expect(partial.sentenceOffsets == offsets)

        let coverage = map(sentences, [partial])
        #expect((0..<4).allSatisfy(coverage.isCovered))
        #expect(coverage.holes(in: 0..<10) == [4..<10])
        #expect(salvage.remaining == 4..<10)
        #expect(coverage.location(covering: 0) == CoverageMap.Location(pieceID: partial.id, entryIndex: 0, runLength: 4))
        #expect(abs(coverage.coveredDuration(from: 0) - 24.6) < 1e-9)
        #expect(abs((coverage.duration(ofSentence: 3) ?? 0) - 6.2) < 1e-9)
        #expect(coverage.duration(ofSentence: 4) == nil)
        #expect(coverage.orphanedPieceIDs.isEmpty)
        // Persistence round trip, like any other piece.
        let reloaded = try JSONDecoder().decode(StoredPiece.self, from: JSONEncoder().encode(partial))
        #expect(reloaded == partial)

        // Offsets that do not match the kept sentences are dropped rather than stored wrong.
        let unaligned = try #require(salvage.storedPiece(
            bookID: "book", chapterIndex: 0, fingerprint: testVoice, duration: 24.6,
            sentenceOffsets: Array(offsets.dropLast()), byteCount: 147_600, createdAt: testDate))
        #expect(unaligned.sentenceOffsets == nil)
        #expect(abs(map(sentences, [unaligned]).coveredDuration(from: 0) - 24.6) < 1e-9)

        // A later piece over the same text (a bulk download made before the drop was known)
        // still leaves every sentence with exactly one preferred source.
        let whole = stored(piece)
        let both = map(sentences, [partial, whole])
        #expect(both.holes(in: 0..<10) == [])
        #expect(both.piece(covering: 0)?.id == whole.id)
    }

    /// Salvage re-requests exactly the sentences that were not received: whatever the piece
    /// and wherever it was cut, the kept part plus the re-requests buy each sentence once.
    @Test func salvageReRequestsExactlyTheUnreceivedSentences() {
        var rng = SplitMix64(seed: 808)
        for round in 0..<40 {
            let sentences = ttsSentences(for: randomChapterText(paragraphs: 40, using: &rng))
            let requestSize = [300, 700, 1000][round % 3]
            let planner = PiecePlanner(sentences: sentences, requestSize: requestSize)
            let planned = planner.plan(hole: 0..<sentences.count)
            // Everything except one piece arrives whole; that one is cut at a random boundary.
            let dropped = Int.random(in: 0..<planned.count, using: &rng)
            let piece = planned[dropped]
            let confirmed: Int? = Bool.random(using: &rng) && piece.sentences.count > 1
                ? Int.random(in: 0..<piece.sentences.count - 1, using: &rng) : nil
            let salvage = planner.salvage(piece, lastConfirmedEntry: confirmed)

            let keptCount = (confirmed ?? -1) + 1
            #expect((salvage.kept?.sentences ?? []) == Array(piece.sentences[..<keptCount]))
            #expect((salvage.lost?.sentences ?? []) == Array(piece.sentences[keptCount...]))
            // Counted: what was sent less what is kept (and less the one separator at the cut).
            let whole = billable(piece.ttsText)
            let parts = salvage.keptBillable(billable) + salvage.lostBillable(billable)
            #expect(parts == whole || parts == whole - 1)
            #expect(salvage.lostCharacterCount == piece.characterCount - (salvage.kept?.characterCount ?? 0))

            var pieces = planned.enumerated().filter { $0.offset != dropped }.map { stored($0.element) }
            if let partial = salvage.storedPiece(
                bookID: "book", chapterIndex: 0, fingerprint: testVoice,
                duration: Double(salvage.kept?.characterCount ?? 0) * 0.2, byteCount: 1, createdAt: testDate) {
                pieces.append(partial)
            }
            // The only hole is what was not received.
            let coverage = map(sentences, pieces)
            #expect(coverage.holes(in: 0..<sentences.count).flatMap { spokenIndices(sentences, in: $0) }
                == spokenIndices(sentences, in: salvage.remaining ?? 0..<0))

            // Re-request under rule 3 until the hole is gone: first the retry, then small pieces.
            var requested: [StoredPiece.SentenceEntry] = []
            var next = salvage.retry
            var guardCount = 0
            while let request = next, guardCount < 200 {
                guardCount += 1
                #expect(request.characterCount <= 80 || request.sentences.count == 1)
                requested += request.sentences
                pieces.append(stored(request))
                let hole = map(sentences, pieces).holes(in: 0..<sentences.count).first
                next = hole.flatMap { planner.firstPieceAfterTrouble(in: $0) }
            }
            #expect(requested == Array(piece.sentences[keptCount...]))
            #expect(map(sentences, pieces).holes(in: 0..<sentences.count) == [])
            // Nothing was bought twice: every sentence has exactly one stored entry.
            let bought = pieces.flatMap(\.sentences)
            #expect(bought.count == spokenIndices(sentences, in: 0..<sentences.count).count)
            #expect(Set(bought).count == bought.count)
        }
    }
}

@Suite struct HandoffPlannerTests {
    /// 60 sentences of 20 characters, paragraphs of 6. The on-device voice needs 0.25 s per
    /// character at the current speed: 5 s per sentence.
    static let sentences = syntheticSentences(Array(repeating: 20, count: 60), paragraphs: (0..<60).map { $0 / 6 })

    private let planner = HandoffPlanner(requestSize: 700, latency: .seed)

    private func coverage(storing ranges: [Range<Int>] = [], sentences: [TTSSentence] = HandoffPlannerTests.sentences) -> CoverageMap {
        let whole = PiecePlanner(sentences: sentences, requestSize: 1000)
        return CoverageMap(
            chapterIndex: 0, fingerprint: testVoice, sentences: sentences,
            pieces: ranges.flatMap { whole.plan(hole: $0) }.map { stored($0) })
    }

    private func local(_ sentence: Int, remaining: TimeInterval, perCharacter: TimeInterval = 0.25) -> HandoffPlanner.LocalPlayhead {
        .init(sentence: sentence, remainingSeconds: remaining, secondsPerCharacter: perCharacter)
    }

    /// The caps of the gate's permit (`TextPermit.planningCaps`) limit the hand-off piece,
    /// and with it the lead, without the caller working anything out.
    @Test func thePermitsCapsLimitThePieceAndTheLead() throws {
        let caps = PlanningCaps(maxPieceCharacters: 80, sizeCeiling: 350, maxRequestsInFlight: 1, lastDeliveredCharacters: 40)
        let limited = planner.limited(by: caps)
        #expect(limited.maxCharacters == 40)
        #expect(abs(limited.leadSeconds(lastCheckRoundTrip: 0.1) - (0.1 + 0.9 + 2)) < 1e-9)
        let target = try #require(limited.target(coverage: coverage(), local: local(0, remaining: 1), lastCheckRoundTrip: 0.1))
        #expect(target.piece.characterCount == 40)
        // The same as handing over the delivered size by hand.
        #expect(target == planner.target(
            coverage: coverage(), local: local(0, remaining: 1), lastCheckRoundTrip: 0.1, lastDeliveredCharacters: 40))
        // Caps only lower the size: a hand-off piece is never above 80 characters.
        #expect(planner.limited(by: PlanningCaps(maxPieceCharacters: 700)).maxCharacters == 80)
        #expect(planner.limited(by: .none) == planner)
        #expect(planner.limited(by: PlanningCaps(maxPieceCharacters: 80, lastDeliveredCharacters: 0)).maxCharacters == 1)
    }

    /// lead = last check round trip + expected latency for that size + 2 s.
    @Test func theLeadIsCheckRoundTripPlusLatencyPlusTwoSeconds() {
        // 80 characters at the seed: 0.5 + 0.8 = 1.3 s.
        #expect(abs(planner.leadSeconds(lastCheckRoundTrip: 0.1) - 3.4) < 1e-9)
        #expect(abs(planner.leadSeconds(lastCheckRoundTrip: 0.9) - 4.2) < 1e-9)
        #expect(abs(planner.leadSeconds(lastCheckRoundTrip: -1) - 3.3) < 1e-9)
        // A piece limited by what was last delivered is expected sooner.
        #expect(abs(planner.leadSeconds(lastCheckRoundTrip: 0.1, lastDeliveredCharacters: 30) - 2.9) < 1e-9)
        // A slow link, as estimated from successful requests.
        let slow = HandoffPlanner(requestSize: 700, latency: LatencyModel(fixed: 3, perCharacter: 0.05))
        #expect(abs(slow.leadSeconds(lastCheckRoundTrip: 0.1) - 9.1) < 1e-9)
        #expect(planner.pieceLimit() == 80)
        #expect(HandoffPlanner(requestSize: 50).pieceLimit() == 50)
        #expect(HandoffPlanner(maxCharacters: 300).pieceLimit() == 80)
        #expect(planner.pieceLimit(lastDeliveredCharacters: 0) == 1)
    }

    /// "normally 2 sentences, 1 when the sentence being spoken leaves enough time".
    @Test func theTargetIsTwoSentencesAheadOrOneWhenThereIsTime() throws {
        let map = coverage()
        // 2 s left in sentence 12: the next sentence starts too soon (lead 3.4 s).
        let two = try #require(planner.target(coverage: map, local: local(12, remaining: 2), lastCheckRoundTrip: 0.1))
        #expect(two.startSentence == 14)
        #expect(two.leadSentences == 2)
        #expect(abs(two.leadSeconds - 3.4) < 1e-9)
        #expect(two.secondsUntilStart == 7)
        #expect(two.retargets == 0)
        // 4 s left: there is time for the very next sentence.
        let one = try #require(planner.target(coverage: map, local: local(12, remaining: 4), lastCheckRoundTrip: 0.1))
        #expect(one.startSentence == 13)
        #expect(one.leadSentences == 1)
        #expect(one.secondsUntilStart == 4)
        // The boundary: exactly the lead is enough, just under is not.
        #expect(planner.target(coverage: map, local: local(12, remaining: 3.41), lastCheckRoundTrip: 0.1)?.leadSentences == 1)
        #expect(planner.target(coverage: map, local: local(12, remaining: 3.39), lastCheckRoundTrip: 0.1)?.leadSentences == 2)
        // The start is always ahead of the local playhead, and far enough.
        for remaining in stride(from: 0.0, through: 5, by: 0.25) {
            let target = try #require(planner.target(coverage: map, local: local(12, remaining: remaining), lastCheckRoundTrip: 0.1))
            #expect(target.startSentence > 12)
            #expect(target.secondsUntilStart >= target.leadSeconds)
            #expect(target.leadSentences <= 2)
        }
    }

    @Test func aSlowLinkOrShortSentencesPushTheTargetFurther() throws {
        let map = coverage()
        // Lead 9.1 s with 5 s sentences and 2 s left: 2, 7, 12 -> the third sentence ahead.
        let slow = HandoffPlanner(requestSize: 700, latency: LatencyModel(fixed: 3, perCharacter: 0.05))
        let target = try #require(slow.target(coverage: map, local: local(12, remaining: 2), lastCheckRoundTrip: 0.1))
        #expect(target.startSentence == 15)
        #expect(target.leadSentences == 3)
        // A slow check alone does the same.
        #expect(planner.target(coverage: map, local: local(12, remaining: 2), lastCheckRoundTrip: 6)?.startSentence == 15)

        // One-second sentences: the lead is a time, not a count.
        let short = syntheticSentences(Array(repeating: 4, count: 40))
        let far = try #require(planner.target(
            coverage: coverage(sentences: short), local: local(10, remaining: 0.5), lastCheckRoundTrip: 0.1))
        #expect(far.startSentence == 14)             // starts in 0.5 + 3 × 1 = 3.5 s
        #expect(far.leadSentences == 4)
        #expect(far.secondsUntilStart == 3.5)
    }

    /// "it ends at a paragraph end only if that is within 80 characters, otherwise at a
    /// sentence end".
    @Test func thePieceEndsAtAParagraphEndOnlyWithinEightyCharacters() throws {
        let map = coverage()
        // Sentences 12...17 are one paragraph. From 14: four sentences (80) fit; the paragraph
        // end is exactly there.
        let exact = try #require(planner.target(coverage: map, local: local(12, remaining: 2), lastCheckRoundTrip: 0.1))
        #expect(exact.piece.sentenceRange == 14..<18)
        #expect(exact.piece.characterCount == 80)
        #expect(exact.piece.sizeLimit == 80)
        // From 16: the paragraph ends after two sentences (40 characters). The piece stops
        // there and does not run into the next paragraph, although 80 would fit.
        let short = try #require(planner.target(coverage: map, local: local(14, remaining: 2), lastCheckRoundTrip: 0.1))
        #expect(short.piece.sentenceRange == 16..<18)
        #expect(short.piece.characterCount == 40)
        // From 13: the paragraph end is 100 characters away, so the piece ends at a sentence end.
        let long = try #require(planner.target(coverage: map, local: local(12, remaining: 4), lastCheckRoundTrip: 0.1))
        #expect(long.piece.sentenceRange == 13..<17)
        #expect(long.piece.characterCount == 80)
        // No larger than what the last response delivered.
        let small = try #require(planner.target(
            coverage: map, local: local(12, remaining: 4), lastCheckRoundTrip: 0.1, lastDeliveredCharacters: 45))
        #expect(small.piece.sentenceRange == 13..<15)
        // A sentence longer than the cap is sent whole.
        let odd = syntheticSentences([20, 20, 130, 20])
        let whole = try #require(planner.target(
            coverage: coverage(sentences: odd), local: local(0, remaining: 0), lastCheckRoundTrip: 0.1))
        #expect(whole.piece.sentenceRange == 2..<3)
        #expect(whole.piece.characterCount == 130)
    }

    @Test func nothingIsRequestedThatIsStoredInFlightOrSkipped() throws {
        // The target sentence already has cloud audio: playback switches back there by itself.
        #expect(planner.target(coverage: coverage(storing: [14..<20]), local: local(12, remaining: 2), lastCheckRoundTrip: 0.1) == nil)
        #expect(planner.target(coverage: coverage(), local: local(12, remaining: 2), lastCheckRoundTrip: 0.1, inFlight: [14..<16]) == nil)
        // The piece stops before stored or in-flight text.
        let stored = try #require(planner.target(
            coverage: coverage(storing: [15..<20]), local: local(12, remaining: 2), lastCheckRoundTrip: 0.1))
        #expect(stored.piece.sentenceRange == 14..<15)
        let flying = try #require(planner.target(
            coverage: coverage(), local: local(12, remaining: 2), lastCheckRoundTrip: 0.1, inFlight: [16..<18]))
        #expect(flying.piece.sentenceRange == 14..<16)
        // Skipped sentences are not spoken by either voice: they are not counted as lead.
        let gaps = syntheticSentences(Array(repeating: 20, count: 20), skipped: [13, 14])
        let target = try #require(planner.target(
            coverage: coverage(sentences: gaps), local: local(12, remaining: 2), lastCheckRoundTrip: 0.1))
        #expect(target.startSentence == 16)
        #expect(target.leadSentences == 2)
        // The chapter ends before the lead is over: the caller plans in the next chapter.
        #expect(planner.target(coverage: coverage(), local: local(59, remaining: 2), lastCheckRoundTrip: 0.1) == nil)
        #expect(planner.target(coverage: coverage(), local: local(58, remaining: 2), lastCheckRoundTrip: 0.1) == nil)
        #expect(planner.target(coverage: coverage(), local: local(58, remaining: 4), lastCheckRoundTrip: 0.1)?.startSentence == 59)
    }

    /// Step 3: a late piece re-sets the target once, with doubled lead.
    @Test func aLatePieceReSetsTheTargetOnceWithDoubledLead() throws {
        let first = try #require(planner.target(coverage: coverage(), local: local(12, remaining: 2), lastCheckRoundTrip: 0.1))
        #expect(first.piece.sentenceRange == 14..<18)
        // It arrived when the on-device voice was already past it. The piece stays stored.
        let late = coverage(storing: [14..<18])
        let second = try #require(planner.retarget(
            after: first, coverage: late, local: local(18, remaining: 1), lastCheckRoundTrip: 0.1))
        #expect(abs(second.leadSeconds - 6.8) < 1e-9)
        #expect(second.retargets == 1)
        // 1, 6, 11 s: the third sentence ahead is the first one 6.8 s away.
        #expect(second.startSentence == 21)
        #expect(second.leadSentences == 3)
        #expect(second.secondsUntilStart == 11)
        #expect(second.piece.sentenceRange == 21..<24)       // to the paragraph end, within 80
        // Only once.
        #expect(planner.retarget(after: second, coverage: late, local: local(24, remaining: 1), lastCheckRoundTrip: 0.1) == nil)
        // A fresh target after the next passed check starts over.
        #expect(planner.target(coverage: late, local: local(24, remaining: 1), lastCheckRoundTrip: 0.1)?.retargets == 0)
        // Doubling uses the current check time and delivered size.
        let slowCheck = try #require(planner.retarget(
            after: first, coverage: late, local: local(18, remaining: 1), lastCheckRoundTrip: 1.1, lastDeliveredCharacters: 30))
        #expect(abs(slowCheck.leadSeconds - 7.8) < 1e-9)     // 2 × (1.1 + 0.8 + 2)
        #expect(slowCheck.piece.characterCount == 20)
    }
}
