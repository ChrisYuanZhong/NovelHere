import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

// design-2 §2.2, §2.3 and decision 85: the request ladders. `.start` = [first] then the
// grow-with-time ramp; `.retune` = [20 × the speed, first after 3 s heard] then the same
// ramp. The planner is stateless: the step is the number of pieces from the anchor on.

@Suite struct AheadPlannerLadderTests {
    /// 400 sentences of 20 characters in one paragraph; at 0.2 s per character a sentence is 4 s.
    static let sentences = syntheticSentences(Array(repeating: 20, count: 400))

    /// Azure's silences around every answer (0.84 s measured at 1x), for the tests that
    /// time the retune's First Request.
    static let silences = SynthesisSeeds.audioSecondsPerRequest

    /// `padding`: audio seconds every request adds (`AudioLengthModel.perRequest`).
    private func planner(
        first: Int = 100, later: Int = 1000, latency: LatencyModel = .seed, secondsPerCharacter: Double = 0.2,
        speed: Double = 1, firstByte: TimeInterval = SynthesisSeeds.firstByteSeconds, padding: TimeInterval = 0
    ) -> AheadPlanner {
        AheadPlanner(
            policy: BufferPolicy(
                settings: BufferSettings(aheadMinutes: 10), synthesisSpeed: speed, secondsPerCharacter: secondsPerCharacter,
                firstRequestCharacters: first),
            requestSize: later, latency: latency,
            audio: AudioLengthModel(perCharacter: secondsPerCharacter, perRequest: padding), firstByteSeconds: firstByte)
    }

    /// Each range is one stored piece.
    private func coverage(
        storing ranges: [Range<Int>] = [], sentences: [TTSSentence] = AheadPlannerLadderTests.sentences,
        secondsPerCharacter: Double = 0.2, padding: TimeInterval = 0
    ) -> CoverageMap {
        let planner = PiecePlanner(sentences: sentences, requestSize: 1000)
        let pieces = ranges.map {
            stored(planner.makePiece($0, sizeLimit: 1000), secondsPerCharacter: secondsPerCharacter, padding: padding)
        }
        return CoverageMap(chapterIndex: 0, fingerprint: testVoice, sentences: sentences, pieces: pieces)
    }

    /// The sentence and the offset in it after `seconds` of `coverage` heard from `sentence`.
    private func position(after seconds: TimeInterval, from sentence: Int, in coverage: CoverageMap) -> (Int, TimeInterval) {
        var sentence = sentence
        var left = seconds
        while let duration = coverage.duration(ofSentence: sentence), left >= duration {
            left -= duration
            sentence += 1
        }
        return (sentence, left)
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
        #expect(start.steps(first: 100, speed: 1) == [100])
        #expect(start.steps(first: 100, speed: 3) == [100])
        // UPDATE 5: the retune step is 20 × the new speed, rounded, computed in one place.
        let retune = AheadPlanner.Ladder(kind: .retune, anchorSentence: 3)
        #expect(retune.steps(first: 100, speed: 0.5) == [10, 100])
        #expect(retune.steps(first: 100, speed: 1) == [20, 100])
        #expect(retune.steps(first: 100, speed: 2) == [40, 100])
        #expect(retune.steps(first: 100, speed: 3) == [60, 100])
        #expect(retune.steps(first: 100, speed: 1.25) == [25, 100])
        #expect(RetuneDefaults.firstStepCharacters(atSpeed: 0.75) == 15)
        #expect(RetuneDefaults.firstStepCharacters(atSpeed: .nan) == 20)
        #expect(RetuneDefaults.firstStepCharacters(atSpeed: 0) == 20)
        // The step is never above the first size; a size below 1 counts as 1.
        #expect(retune.steps(first: 50, speed: 3) == [50, 50])
        #expect(retune.steps(first: 0, speed: 1) == [1, 1])
        #expect(AheadPlanner.Ladder(kind: .start, anchorSentence: -4).anchorSentence == 0)
    }

    /// `.start` (Play, every jump, the return from the on-device voice): the first size at
    /// once, then the one grow-with-time ramp: nothing until 3 s heard, a second piece of
    /// 150-300, then pieces of at most half of 4 × the time stayed, up to the request size.
    @Test func aStartBuysFirstThenTheGrowWithTimeRamp() throws {
        let planner = planner()
        let ladder = AheadPlanner.Ladder(kind: .start, anchorSentence: 37)
        let (first, firstPriority) = try #require(request(planner.next(coverage: coverage(), demand: demand(37, ladder), caps: .none)))
        #expect(firstPriority == .interactive)
        #expect(first.sentenceRange == 37..<42)
        #expect(first.sizeLimit == 100)
        // While seeks keep coming the first piece is at most 100, whatever the first size.
        let rapid = try #require(request(self.planner(first: 300).next(
            coverage: coverage(), demand: demand(37, ladder, seeksKeepComing: true), caps: .none)))
        #expect(rapid.piece.characterCount == 100)
        // In flight, or stored and played under 3 s: nothing more.
        #expect(planner.next(coverage: coverage(), demand: demand(37, ladder, inFlight: [37..<42]), caps: .none) == .wait(.enoughAhead))
        let one = coverage(storing: [37..<42])
        #expect(planner.ladderProgress(coverage: one, demand: demand(37, ladder))?.nextStep == nil)
        #expect(planner.next(coverage: one, demand: demand(37, ladder, stayed: 2.9, played: 2.9), caps: .none) == .wait(.enoughAhead))
        #expect(planner.wantedPriority(coverage: one, demand: demand(37, ladder, stayed: 2.9, played: 2.9)) == nil)
        // At 3 s: the ramp's second piece, at most 150 at 1x, playback class.
        let (second, secondPriority) = try #require(request(planner.next(
            coverage: one, demand: demand(37, ladder, stayed: 3, played: 3), caps: .none)))
        #expect(secondPriority == .playback)
        #expect(second.sentenceRange == 42..<49)
        #expect(second.characterCount == 140)
        #expect(second.sizeLimit == 150)
        // The same moment without a ladder buys the same piece: one ramp for every start.
        let (plain, _) = try #require(request(planner.next(coverage: one, demand: demand(37, nil, stayed: 3, played: 3), caps: .none)))
        #expect(plain == second)
        // At 30 s heard the target is 120 s and a piece is worth at most 60 s: 300 characters.
        let two = coverage(storing: [37..<42, 42..<49])
        let (grown, grownPriority) = try #require(request(planner.next(
            coverage: two, demand: demand(44, ladder, stayed: 30), caps: .none)))
        #expect(grownPriority == .playback)
        #expect(grown.sentenceRange == 49..<64)
        #expect(grown.characterCount == 300)
        // From about 75 s heard the ramp is over: the request size.
        let (full, _) = try #require(request(planner.next(coverage: two, demand: demand(44, ladder, stayed: 75), caps: .none)))
        #expect(full.characterCount == 1000)
    }

    /// `.retune` (a speed or voice change; decision 50: the sentence restarts at once): the
    /// step at once, then the First Request after 3 s heard since the restart (the owner:
    /// "this should also wait for 3s"), then the ramp. At every speed the step lasts about
    /// 4 s and Azure's silences, so the First Request waits behind it.
    @Test(arguments: [(0.5, 10), (1.0, 20), (2.0, 40), (3.0, 60)])
    func aRetuneBuysItsStepThenTheFirstSizeAfterThreeSeconds(speed: Double, step size: Int) throws {
        let sentences = syntheticSentences(Array(repeating: 10, count: 400))
        let pace = 0.2 / speed
        let planner = planner(secondsPerCharacter: pace, speed: speed, padding: Self.silences)
        let ladder = AheadPlanner.Ladder(kind: .retune, anchorSentence: 50)
        let empty = coverage(sentences: sentences, secondsPerCharacter: pace)
        let (step, stepPriority) = try #require(request(planner.next(coverage: empty, demand: demand(50, ladder), caps: .none)))
        #expect(stepPriority == .interactive)
        #expect(step.sizeLimit == size)
        #expect(step.characterCount == size)
        let end = step.sentenceRange.upperBound
        // In flight or heard under 3 s: the First Request waits (4.84 s of step, 1.84 s of
        // it left at 3 s: more than the first byte and the margin).
        #expect(planner.next(coverage: empty, demand: demand(50, ladder, inFlight: [step.sentenceRange]), caps: .none)
            == .wait(.enoughAhead))
        let heard = coverage(storing: [step.sentenceRange], sentences: sentences, secondsPerCharacter: pace, padding: Self.silences)
        let (early, earlyOffset) = position(after: 2.9, from: 50, in: heard)
        #expect(planner.next(coverage: heard, demand: demand(early, ladder, stayed: 2.9, played: earlyOffset), caps: .none)
            == .wait(.enoughAhead))
        #expect(planner.wantedPriority(coverage: heard, demand: demand(early, ladder, stayed: 2.9, played: earlyOffset)) == nil)
        // At 3 s: the first size, bought ahead on time (1.84 s queued: more than the first
        // byte and the margin, the same fit that let it wait).
        let (at3, offset) = position(after: 3, from: 50, in: heard)
        let (first, firstPriority) = try #require(request(planner.next(
            coverage: heard, demand: demand(at3, ladder, stayed: 3, played: offset), caps: .none)))
        #expect(firstPriority == .playback)
        #expect(first.sentenceRange == end..<(end + 10))
        #expect(first.sizeLimit == 100)
    }

    /// The exception: when the step's audio would run out before the First Request could
    /// arrive if it waited for the 3 s (a short sentence), it goes just in time: at the last
    /// look (the next one is at most `SeekBuyingDefaults.stayRefreshSeconds` away) after
    /// which the step would no longer last its first byte and the margin. Not as soon as
    /// the 3 s are known to be out of reach: a listener who moves on before then buys
    /// nothing more. Never an extra piece: it is the same First Request, sent earlier.
    @Test func aShortStepSendsTheFirstSizeJustInTime() throws {
        let sentences = syntheticSentences([8] + Array(repeating: 20, count: 100))
        let planner = planner(padding: Self.silences)
        let ladder = AheadPlanner.Ladder(kind: .retune, anchorSentence: 0)
        let empty = coverage(sentences: sentences)
        let (step, _) = try #require(request(planner.next(coverage: empty, demand: demand(0, ladder), caps: .none)))
        #expect(step.sentenceRange == 0..<1)
        // 2.44 s of step in flight, nothing heard: at the next look (when it is heard, or
        // 1 s into it) 1.44 s are left, more than the first byte (0.9 s) and the margin
        // (0.3 s): it waits, although the 3 s cannot be reached.
        #expect(planner.next(coverage: empty, demand: demand(0, ladder, inFlight: [0..<1]), caps: .none) == .wait(.enoughAhead))
        // 1 s into it, 1.44 s are left and the next look would leave 0.44 s: it goes now,
        // bought ahead (1.44 s is more than the first byte and the margin).
        let short = coverage(storing: [0..<1], sentences: sentences, padding: Self.silences)
        let (first, priority) = try #require(request(planner.next(
            coverage: short, demand: demand(0, ladder, stayed: 1, played: 1), caps: .none)))
        #expect(first.sentenceRange == 1..<6)
        #expect(priority == .playback)
        // A whole step (4.84 s) with 2.34 s left at 2.5 s heard still waits: 1.84 s would
        // be left at 3 s, more than the first byte (0.9 s) and the margin (0.3 s).
        let ladder50 = AheadPlanner.Ladder(kind: .retune, anchorSentence: 50)
        let heard = coverage(storing: [50..<51], padding: Self.silences)
        #expect(planner.next(coverage: heard, demand: demand(50, ladder50, stayed: 2.5, played: 2.5), caps: .none) == .wait(.enoughAhead))
        // A config whose first bytes take 1.6 s (a fit of 1.9 s) waits at 0.5 s heard (3.34
        // s left at the next look) and goes at 2 s heard (1.84 s would be left at 3 s).
        let slowBytes = self.planner(firstByte: 1.6, padding: Self.silences)
        #expect(slowBytes.next(coverage: heard, demand: demand(50, ladder50, stayed: 0.5, played: 0.5), caps: .none) == .wait(.enoughAhead))
        let (later, _) = try #require(request(slowBytes.next(
            coverage: heard, demand: demand(50, ladder50, stayed: 2, played: 2), caps: .none)))
        #expect(later.sentenceRange == 51..<56)
    }

    /// design-2 §1.5: the step is skipped when the anchor sentence is already stored or in
    /// flight for the new fingerprint (an earlier speed again, or a re-anchor). The First
    /// Request still waits for the 3 s.
    @Test func aStoredOrInFlightAnchorSkipsTheStep() throws {
        let planner = planner()
        let ladder = AheadPlanner.Ladder(kind: .retune, anchorSentence: 50)
        // A piece stored from before covers the anchor: 12 s from the anchor on.
        let around = coverage(storing: [48..<53])
        #expect(planner.ladderProgress(coverage: around, demand: demand(50, ladder))?.nextStep == 1)
        #expect(planner.next(coverage: around, demand: demand(50, ladder), caps: .none) == .wait(.enoughAhead))
        let (afterStored, priority) = try #require(request(planner.next(
            coverage: around, demand: demand(50, ladder, stayed: 3, played: 3), caps: .none)))
        #expect(afterStored.sentenceRange == 53..<58)
        #expect(afterStored.sizeLimit == 100)
        #expect(priority == .playback)              // 9 s queued ≥ the first byte + 1 s
        // The step already in flight.
        #expect(planner.ladderProgress(coverage: coverage(), demand: demand(50, ladder, inFlight: [50..<51]))?.nextStep == 1)
        // More stored from the anchor than the whole ladder's text: no ladder at all.
        let lots = coverage(storing: [50..<120])
        #expect(planner.ladderProgress(coverage: lots, demand: demand(50, ladder))?.nextStep == nil)
    }

    @Test func aFirstSizeAboveTheLaterSizeUsesTheLaterSize() throws {
        let planner = planner(first: 300, later: 200)
        let ladder = AheadPlanner.Ladder(kind: .start, anchorSentence: 0)
        let (first, _) = try #require(request(planner.next(coverage: coverage(), demand: demand(0, ladder), caps: .none)))
        #expect(first.characterCount == 200)
        let (second, _) = try #require(request(planner.next(
            coverage: coverage(storing: [0..<10]), demand: demand(0, ladder, stayed: 3, played: 3), caps: .none)))
        #expect(second.characterCount == 140)
    }

    /// "A sentence longer than a step is sent whole, never split."
    @Test func aSentenceLongerThanAStepIsSentWhole() throws {
        let sentences = syntheticSentences([150, 20, 20] + Array(repeating: 20, count: 100))
        let ladder = AheadPlanner.Ladder(kind: .retune, anchorSentence: 0)
        let (step, _) = try #require(request(planner().next(
            coverage: coverage(sentences: sentences), demand: demand(0, ladder), caps: .none)))
        #expect(step.sentenceRange == 0..<1)
        #expect(step.characterCount == 150)
        // The minimum share of a first piece does not apply to the retune step: a short sentence in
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
        let careful = PlanningCaps(maxPieceCharacters: 120)
        let (second, _) = try #require(request(planner().next(
            coverage: coverage(storing: [0..<5]), demand: demand(0, start, stayed: 3, played: 3), caps: careful)))
        #expect(second.characterCount == 120)
        #expect(second.sizeLimit == 120)
        let retune = AheadPlanner.Ladder(kind: .retune, anchorSentence: 0)
        #expect(planner().next(coverage: coverage(), demand: demand(0, retune), caps: unverified).piece?.characterCount == 20)
    }

    /// A step plays from its first byte, so its size is never cut to the finish latency;
    /// after the ladder the ramp's pieces fit their finish inside the audio queued. Too
    /// little queued for the first byte + 1 s makes a step interactive, still whole.
    @Test func theFirstByteFitThenTheFinishLatencyFit() throws {
        let slow = LatencyModel(fixed: 2, perCharacter: 0.05)
        let planner = planner(latency: slow)
        let retune = AheadPlanner.Ladder(kind: .retune, anchorSentence: 50)
        let around = coverage(storing: [48..<52])
        // 5 s queued at 3 s heard: finish latency would allow (5 − 2 − 2) / 0.05 = 20; the
        // First Request is 100, at playback class (5 s ≥ 0.9 s + 1 s).
        let (first, priority) = try #require(request(planner.next(
            coverage: around, demand: demand(50, retune, stayed: 3, played: 3), caps: .none)))
        #expect(first.characterCount == 100)
        #expect(priority == .playback)
        // A config whose first bytes are slow (17 s): interactive, still whole, and it does
        // not wait for the 3 s (the 8 s ahead would run out before its first byte).
        let lateBytes = self.planner(latency: slow, firstByte: 17)
        let (urgent, urgentPriority) = try #require(request(lateBytes.next(
            coverage: around, demand: demand(50, retune), caps: .none)))
        #expect(urgent.characterCount == 100)
        #expect(urgentPriority == .interactive)
        // After the ladder: 48 s queued, the next piece fits its finish inside them.
        let start = AheadPlanner.Ladder(kind: .start, anchorSentence: 37)
        let after = coverage(storing: [37..<42, 42..<92])
        let (next, nextPriority) = try #require(request(planner.next(
            coverage: after, demand: demand(80, start, stayed: 80), caps: .none)))
        #expect(nextPriority == .playback)
        #expect(next.sentenceRange.lowerBound == 92)
        #expect(next.characterCount == 880)          // (48 − 2 − 2) / 0.05
    }

    /// The owner on 2x and 3x (decision 85): no extra just-in-time first pieces. When the
    /// retune's two steps are bought and 3 s are heard, the ramp goes on with its second
    /// piece (300 from 2x) at playback class, not another 100-character piece.
    @Test(arguments: [2.0, 3.0])
    func atHighSpeedsTheRampFollowsTheLadder(speed: Double) throws {
        let pace = 0.2 / speed
        let planner = planner(secondsPerCharacter: pace, speed: speed)
        let ladder = AheadPlanner.Ladder(kind: .retune, anchorSentence: 50)
        let stepEnd = 50 + RetuneDefaults.firstStepCharacters(atSpeed: speed) / 20
        // The step (4 s) and the First Request (100 characters: 10 s at 2x, 6.7 s at 3x) are
        // stored; 1 s of the step is left.
        let both = coverage(storing: [50..<stepEnd, stepEnd..<(stepEnd + 5)], secondsPerCharacter: pace)
        let sentenceSeconds = 20 * pace
        let playhead = stepEnd - 1
        let playing = demand(playhead, ladder, stayed: 3, played: sentenceSeconds - 1)
        #expect(planner.ladderProgress(coverage: both, demand: playing)?.nextStep == nil)
        let (piece, priority) = try #require(request(planner.next(coverage: both, demand: playing, caps: .none)))
        #expect(priority == .playback)
        #expect(piece.sentenceRange.lowerBound == stepEnd + 5)
        #expect(piece.characterCount == 300)
        #expect(piece.sizeLimit == 300)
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
