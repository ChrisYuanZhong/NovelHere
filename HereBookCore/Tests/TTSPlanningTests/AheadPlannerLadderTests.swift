import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

// design-2 §2.2, §2.3: the request ladders. `.start` = [first, later], `.retune` = [20,
// first, later], `.seek` = [first] then the grow-with-time ramp. The planner is stateless:
// the step is the number of pieces from the anchor on.

@Suite struct AheadPlannerLadderTests {
    /// 400 sentences of 20 characters in one paragraph; at 0.2 s per character a sentence is 4 s.
    static let sentences = syntheticSentences(Array(repeating: 20, count: 400))

    private func planner(
        first: Int = 100, later: Int = 1000, latency: LatencyModel = .seed, secondsPerCharacter: Double = 0.2,
        firstByte: TimeInterval = SynthesisSeeds.firstByteSeconds
    ) -> AheadPlanner {
        AheadPlanner(
            policy: BufferPolicy(
                settings: BufferSettings(aheadMinutes: 10), secondsPerCharacter: secondsPerCharacter,
                firstRequestCharacters: first),
            requestSize: later, latency: latency, firstByteSeconds: firstByte)
    }

    /// Each range is one stored piece.
    private func coverage(
        storing ranges: [Range<Int>] = [], sentences: [TTSSentence] = AheadPlannerLadderTests.sentences,
        secondsPerCharacter: Double = 0.2
    ) -> CoverageMap {
        let planner = PiecePlanner(sentences: sentences, requestSize: 1000)
        let pieces = ranges.map { stored(planner.makePiece($0, sizeLimit: 1000), secondsPerCharacter: secondsPerCharacter) }
        return CoverageMap(chapterIndex: 0, fingerprint: testVoice, sentences: sentences, pieces: pieces)
    }

    private func demand(
        _ playhead: Int, _ ladder: AheadPlanner.Ladder?, stayed: TimeInterval = 0, played: TimeInterval = 0,
        inFlight: [Range<Int>] = [], seeksKeepComing: Bool = false
    ) -> AheadPlanner.Demand {
        AheadPlanner.Demand(
            playheadSentence: playhead, playheadAudioOffset: played, stayedSeconds: stayed, inFlight: inFlight,
            playbackRequestsInFlight: inFlight.count, seeksKeepComing: seeksKeepComing, ladder: ladder)
    }

    private func request(
        _ decision: AheadPlanner.Decision, sourceLocation: SourceLocation = #_sourceLocation
    ) -> (piece: PlannedPiece, priority: PlanningPriority)? {
        guard case .request(let piece, let priority) = decision else {
            Issue.record("expected a request, got \(decision)", sourceLocation: sourceLocation)
            return nil
        }
        return (piece, priority)
    }

    @Test func theStepSizes() {
        let start = AheadPlanner.Ladder(kind: .start, anchorSentence: 3)
        #expect(start.steps(first: 100, later: 1000) == [100, 1000])
        #expect(AheadPlanner.Ladder(kind: .seek, anchorSentence: 3).steps(first: 100, later: 1000) == [100])
        #expect(AheadPlanner.Ladder(kind: .retune(cutDone: false), anchorSentence: 3).steps(first: 100, later: 1000) == [20, 100, 1000])
        // First never above later; the 20 never above first.
        #expect(start.steps(first: 300, later: 200) == [200, 200])
        #expect(AheadPlanner.Ladder(kind: .retune(cutDone: true), anchorSentence: 0).steps(first: 10, later: 50) == [10, 10, 50])
        #expect(AheadPlanner.Ladder(kind: .seek, anchorSentence: -4).anchorSentence == 0)
    }

    /// `.start`: first at once, then later after the 3 s stay, then the normal rules.
    @Test func aStartBuysFirstThenLaterAfterThreeSeconds() throws {
        let planner = planner()
        let ladder = AheadPlanner.Ladder(kind: .start, anchorSentence: 37)
        let (first, firstPriority) = try #require(request(planner.next(coverage: coverage(), demand: demand(37, ladder), caps: .none)))
        #expect(firstPriority == .interactive)
        #expect(first.sentenceRange == 37..<42)
        #expect(first.sizeLimit == 100)
        // In flight, or stored and played under 3 s: nothing more.
        #expect(planner.next(coverage: coverage(), demand: demand(37, ladder, inFlight: [37..<42]), caps: .none) == .wait(.enoughAhead))
        let one = coverage(storing: [37..<42])
        #expect(planner.next(coverage: one, demand: demand(37, ladder, stayed: 2.9, played: 2.9), caps: .none) == .wait(.enoughAhead))
        #expect(planner.wantedPriority(coverage: one, demand: demand(37, ladder, stayed: 2.9, played: 2.9)) == nil)
        // At 3 s: the later size, whole, at playback class (17 s queued ≥ the first byte + 1 s).
        let (later, laterPriority) = try #require(request(planner.next(coverage: one, demand: demand(37, ladder, stayed: 3, played: 3), caps: .none)))
        #expect(laterPriority == .playback)
        #expect(later.sentenceRange == 42..<92)
        #expect(later.characterCount == 1000)
        #expect(planner.wantedPriority(coverage: one, demand: demand(37, ladder, stayed: 3, played: 3)) == .playback)
        // Both bought: the ladder is over, and 217 s are queued.
        let two = coverage(storing: [37..<42, 42..<92])
        #expect(planner.ladderProgress(coverage: two, demand: demand(37, ladder, stayed: 3, played: 3))?.nextStep == nil)
        #expect(planner.next(coverage: two, demand: demand(37, ladder, stayed: 3, played: 3), caps: .none) == .wait(.enoughAhead))
        // Without a ladder the same moment buys a seek's second piece of 150 at most.
        let (seekSecond, _) = try #require(request(planner.next(coverage: one, demand: demand(37, nil, stayed: 3, played: 3), caps: .none)))
        #expect(seekSecond.characterCount == 140)
    }

    /// `.retune`: 20, then first at once, then later only after the cut and 3 s.
    @Test func aRetuneBuysTwentyThenFirstThenLaterAfterTheCut() throws {
        let planner = planner()
        let pending = AheadPlanner.Ladder(kind: .retune(cutDone: false), anchorSentence: 50)
        let (twenty, twentyPriority) = try #require(request(planner.next(coverage: coverage(), demand: demand(50, pending, stayed: 40), caps: .none)))
        #expect(twentyPriority == .interactive)
        #expect(twenty.sentenceRange == 50..<51)
        #expect(twenty.sizeLimit == 20)
        // The first size at once, while the 20 is still in flight.
        let (first, firstPriority) = try #require(request(planner.next(
            coverage: coverage(), demand: demand(50, pending, stayed: 40, inFlight: [50..<51]), caps: .none)))
        #expect(firstPriority == .interactive)
        #expect(first.sentenceRange == 51..<56)
        // Never the later size before the cut, however long the stay.
        let both = coverage(storing: [50..<51, 51..<56])
        for stayed in [0.0, 3, 100] {
            #expect(planner.next(coverage: both, demand: demand(50, pending, stayed: stayed), caps: .none) == .wait(.enoughAhead))
        }
        #expect(planner.next(
            coverage: coverage(), demand: demand(50, pending, stayed: 100, inFlight: [50..<51, 51..<56]), caps: .none)
            == .wait(.enoughAhead))
        // After the cut, 3 s at the new setting.
        let cut = AheadPlanner.Ladder(kind: .retune(cutDone: true), anchorSentence: 50)
        #expect(planner.next(coverage: both, demand: demand(50, cut, stayed: 2.9, played: 2.9), caps: .none) == .wait(.enoughAhead))
        let (later, laterPriority) = try #require(request(planner.next(coverage: both, demand: demand(50, cut, stayed: 3, played: 3), caps: .none)))
        #expect(laterPriority == .playback)
        #expect(later.sentenceRange == 56..<106)
        #expect(later.characterCount == 1000)
    }

    /// design-2 §1.5: the 20 is skipped when the anchor sentence is already stored or in
    /// flight for the new fingerprint (an earlier speed again, or a re-anchor).
    @Test func aStoredOrInFlightAnchorSkipsTheTwenty() throws {
        let planner = planner()
        let ladder = AheadPlanner.Ladder(kind: .retune(cutDone: false), anchorSentence: 50)
        // A piece stored from before covers the anchor.
        let around = coverage(storing: [48..<53])
        let (afterStored, _) = try #require(request(planner.next(coverage: around, demand: demand(50, ladder), caps: .none)))
        #expect(afterStored.sentenceRange == 53..<58)
        #expect(afterStored.sizeLimit == 100)
        // The 20 already in flight.
        let (afterFlight, _) = try #require(request(planner.next(coverage: coverage(), demand: demand(50, ladder, inFlight: [50..<51]), caps: .none)))
        #expect(afterFlight.sentenceRange == 51..<56)
        // More stored from the anchor than the whole ladder's text: no ladder at all.
        let lots = coverage(storing: [50..<120])
        #expect(planner.ladderProgress(coverage: lots, demand: demand(50, ladder))?.nextStep == nil)
    }

    /// `.seek`: first, then PLAN 6.2's grow-with-time ramp (the return from the on-device
    /// voice is a seek ladder at the hand-back target).
    @Test func aSeekBuysFirstThenTheGrowWithTimeRamp() throws {
        let planner = planner()
        let ladder = AheadPlanner.Ladder(kind: .seek, anchorSentence: 37)
        let (first, priority) = try #require(request(planner.next(coverage: coverage(), demand: demand(37, ladder), caps: .none)))
        #expect(priority == .interactive)
        #expect(first.sentenceRange == 37..<42)
        // While seeks keep coming the first piece is at most 100, whatever the first size.
        let large = self.planner(first: 300)
        let rapid = try #require(request(large.next(coverage: coverage(), demand: demand(37, ladder, seeksKeepComing: true), caps: .none)))
        #expect(rapid.piece.characterCount == 100)
        // Then the second piece of the stay ramp, at most 150.
        let one = coverage(storing: [37..<42])
        let (second, secondPriority) = try #require(request(planner.next(coverage: one, demand: demand(37, ladder, stayed: 3, played: 3), caps: .none)))
        #expect(secondPriority == .playback)
        #expect(second.characterCount == 140)
        #expect(second.sizeLimit == 150)
    }

    @Test func aFirstSizeAboveTheLaterSizeUsesTheLaterSize() throws {
        let planner = planner(first: 300, later: 200)
        let ladder = AheadPlanner.Ladder(kind: .start, anchorSentence: 0)
        let (first, _) = try #require(request(planner.next(coverage: coverage(), demand: demand(0, ladder), caps: .none)))
        #expect(first.characterCount == 200)
        let (later, _) = try #require(request(planner.next(
            coverage: coverage(storing: [0..<10]), demand: demand(0, ladder, stayed: 3, played: 3), caps: .none)))
        #expect(later.characterCount == 200)
    }

    /// "A sentence longer than a step is sent whole, never split."
    @Test func aSentenceLongerThanAStepIsSentWhole() throws {
        let sentences = syntheticSentences([150, 20, 20] + Array(repeating: 20, count: 100))
        let ladder = AheadPlanner.Ladder(kind: .retune(cutDone: false), anchorSentence: 0)
        let (twenty, _) = try #require(request(planner().next(
            coverage: coverage(sentences: sentences), demand: demand(0, ladder), caps: .none)))
        #expect(twenty.sentenceRange == 0..<1)
        #expect(twenty.characterCount == 150)
        // The minimum share of a first piece does not apply to the 20: a short sentence in
        // front of a long one stays alone.
        let shortFirst = syntheticSentences([12, 140] + Array(repeating: 20, count: 100))
        let (alone, _) = try #require(request(planner().next(
            coverage: coverage(sentences: shortFirst), demand: demand(0, ladder), caps: .none)))
        #expect(alone.sentenceRange == 0..<1)
        // It does for a start's first step: the long sentence is taken along.
        let (start, _) = try #require(request(planner().next(
            coverage: coverage(sentences: shortFirst), demand: demand(0, AheadPlanner.Ladder(kind: .start, anchorSentence: 0)),
            caps: .none)))
        #expect(start.sentenceRange == 0..<2)
    }

    /// The gate's caps (PLAN 6.7 rule 3) win over every step.
    @Test func theGatesCapsWin() throws {
        let start = AheadPlanner.Ladder(kind: .start, anchorSentence: 0)
        let unverified = PlanningCaps(maxPieceCharacters: 80)
        let (first, _) = try #require(request(planner().next(coverage: coverage(), demand: demand(0, start), caps: unverified)))
        #expect(first.characterCount == 80)
        let careful = PlanningCaps(maxPieceCharacters: 150)
        let (later, _) = try #require(request(planner().next(
            coverage: coverage(storing: [0..<5]), demand: demand(0, start, stayed: 3, played: 3), caps: careful)))
        #expect(later.characterCount == 140)
        #expect(later.sizeLimit == 150)
        let retune = AheadPlanner.Ladder(kind: .retune(cutDone: false), anchorSentence: 0)
        #expect(planner().next(coverage: coverage(), demand: demand(0, retune), caps: unverified).piece?.characterCount == 20)
    }

    /// A step plays from its first byte, so its size is never cut to the finish latency;
    /// after the ladder the finish-latency fit is back. Too little queued for the first byte
    /// makes the step interactive (audio must start), still whole.
    @Test func theFirstByteFitThenTheFinishLatencyFit() throws {
        let slow = LatencyModel(fixed: 2, perCharacter: 0.05)
        let planner = planner(latency: slow)
        let ladder = AheadPlanner.Ladder(kind: .start, anchorSentence: 37)
        let one = coverage(storing: [37..<42])
        // 17 s queued: finish latency would allow (17 − 2 − 2) / 0.05 = 260; the step is 1,000.
        let (later, priority) = try #require(request(planner.next(coverage: one, demand: demand(37, ladder, stayed: 3, played: 3), caps: .none)))
        #expect(later.characterCount == 1000)
        #expect(priority == .playback)
        // 0.5 s queued: less than the first byte (0.9 s) + 1 s: still the whole step, interactive.
        let (urgent, urgentPriority) = try #require(request(planner.next(
            coverage: one, demand: demand(41, ladder, stayed: 3.5, played: 3.5), caps: .none)))
        #expect(urgent.characterCount == 1000)
        #expect(urgentPriority == .interactive)
        // A config whose first bytes are slow needs more queued for the playback class.
        let lateBytes = self.planner(latency: slow, firstByte: 17)
        #expect(lateBytes.next(coverage: one, demand: demand(37, ladder, stayed: 3, played: 3), caps: .none).piece != nil)
        #expect(lateBytes.wantedPriority(coverage: one, demand: demand(37, ladder, stayed: 3, played: 3)) == .interactive)
        // After the ladder: 48 s queued, the next piece fits its finish inside them.
        let after = coverage(storing: [37..<42, 42..<92])
        let (next, nextPriority) = try #require(request(planner.next(
            coverage: after, demand: demand(80, ladder, stayed: 80), caps: .none)))
        #expect(nextPriority == .playback)
        #expect(next.sentenceRange.lowerBound == 92)
        #expect(next.characterCount == 880)          // (48 − 2 − 2) / 0.05
    }

    /// At 2x a 20-character piece queues about 2.4 s, under the start threshold: without the
    /// ladder the planner would ask for another first-size piece instead of the next step.
    @Test func atTwoTimesTheLadderGoesOnInsteadOfRepeatingAFirstPiece() throws {
        let planner = planner(secondsPerCharacter: 0.1)
        let ladder = AheadPlanner.Ladder(kind: .retune(cutDone: true), anchorSentence: 50)
        // The 20 (2 s) and the first size (10 s) are stored; 3 s are left of them.
        let both = coverage(storing: [50..<51, 51..<56], secondsPerCharacter: 0.1)
        let playing = demand(54, ladder, stayed: 9, played: 1)
        let (step, priority) = try #require(request(planner.next(coverage: both, demand: playing, caps: .none)))
        #expect(step.sentenceRange == 56..<106)
        #expect(step.characterCount == 1000)
        #expect(priority == .playback)
        // Without the ladder: a first piece again, at interactive class.
        var plain = playing
        plain.ladder = nil
        let (again, againPriority) = try #require(request(planner.next(coverage: both, demand: plain, caps: .none)))
        #expect(again.characterCount == 100)
        #expect(againPriority == .interactive)
    }

    /// A ladder whose pieces were heard and then evicted behind the playhead is over.
    @Test func aLadderPlayedLongAgoIsOver() {
        let planner = planner()
        let ladder = AheadPlanner.Ladder(kind: .start, anchorSentence: 10)
        // Only audio from 200 on is still stored; the playhead is at 200.
        let late = coverage(storing: [200..<210])
        #expect(planner.ladderProgress(coverage: late, demand: demand(200, ladder, stayed: 600))?.nextStep == nil)
    }
}
