import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

// The hand-off piece while the on-device voice plays.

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
