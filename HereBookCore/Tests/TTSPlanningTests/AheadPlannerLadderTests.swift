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
        first: Int = 100, later: Int = 1000, latency: LatencyModel = .seed, secondsPerCharacter: Double = 0.2
    ) -> AheadPlanner {
        AheadPlanner(
            policy: BufferPolicy(
                settings: BufferSettings(aheadMinutes: 10), secondsPerCharacter: secondsPerCharacter,
                firstRequestCharacters: first),
            requestSize: later, latency: latency)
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
        #expect(AheadPlanner.Ladder(kind: .retune, anchorSentence: 3).steps(first: 100, later: 1000) == [20, 100, 1000])
        // First never above later; the 20 never above first.
        #expect(start.steps(first: 300, later: 200) == [200, 200])
        #expect(AheadPlanner.Ladder(kind: .retune, anchorSentence: 0).steps(first: 10, later: 50) == [10, 10, 50])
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
        // At 3 s: the later size, whole, at playback class (the 1,000 is expected whole in
        // 10.5 s, inside the 17 s queued less the 2 s margin).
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

    /// Decision 83: the first piece broke early and its re-request (rule 3: no larger than
    /// what arrived) was the chapter title alone, which has played out before 3 s were
    /// heard. Less audio is planned ahead than a first piece takes to be whole, so the
    /// later step goes at once, as a first piece at interactive class, instead of waiting
    /// for a stay that nothing is left to fill. With enough planned ahead it waits as before.
    @Test func aStartWhoseFirstStepPlayedOutBeforeThreeSecondsBuysAtOnce() throws {
        let sentences = syntheticSentences([3, 68] + Array(repeating: 20, count: 50))
        let planner = planner()
        let ladder = AheadPlanner.Ladder(kind: .start, anchorSentence: 0)
        let title = coverage(storing: [0..<1], sentences: sentences)
        let heard = demand(0, ladder, stayed: 0.6, played: 0.6)
        #expect(planner.ladderProgress(coverage: title, demand: heard)?.nextStep == 1)
        let (piece, priority) = try #require(request(planner.next(coverage: title, demand: heard, caps: .none)))
        #expect(priority == .interactive)
        #expect(piece.sentenceRange == 1..<3)
        #expect(piece.sizeLimit == 100)
        #expect(planner.wantedPriority(coverage: title, demand: heard) == .interactive)
        // Its sentence (68 characters, 13.6 s) is stored too: enough ahead, so the later
        // step waits for the 3 s heard.
        let more = coverage(storing: [0..<1, 1..<2], sentences: sentences)
        #expect(planner.next(coverage: more, demand: heard, caps: .none) == .wait(.enoughAhead))
        #expect(planner.wantedPriority(coverage: more, demand: heard) == nil)
        // The same for a retune whose 20 and first steps came out short (3 and 5
        // characters, 1.6 s, 1 s of it heard).
        let shortSentences = syntheticSentences([3, 5, 68] + Array(repeating: 20, count: 50))
        let retune = AheadPlanner.Ladder(kind: .retune, anchorSentence: 0)
        let short = coverage(storing: [0..<1, 1..<2], sentences: shortSentences)
        let late = demand(0, retune, stayed: 1, played: 1)
        #expect(planner.ladderProgress(coverage: short, demand: late)?.nextStep == 2)
        let (retunePiece, retunePriority) = try #require(request(planner.next(coverage: short, demand: late, caps: .none)))
        #expect(retunePriority == .interactive)
        #expect(retunePiece.sentenceRange.lowerBound == 2)
        #expect(retunePiece.sizeLimit == 100)
    }

    /// `.retune` (decision 50: the sentence restarts at once): 20, then first at once, then
    /// later after 3 s heard since the restart.
    @Test func aRetuneBuysTwentyThenFirstThenLaterAfterThreeSeconds() throws {
        let planner = planner()
        let ladder = AheadPlanner.Ladder(kind: .retune, anchorSentence: 50)
        let (twenty, twentyPriority) = try #require(request(planner.next(coverage: coverage(), demand: demand(50, ladder, stayed: 0), caps: .none)))
        #expect(twentyPriority == .interactive)
        #expect(twenty.sentenceRange == 50..<51)
        #expect(twenty.sizeLimit == 20)
        // The first size at once, while the 20 is still in flight.
        let (first, firstPriority) = try #require(request(planner.next(
            coverage: coverage(), demand: demand(50, ladder, stayed: 0, inFlight: [50..<51]), caps: .none)))
        #expect(firstPriority == .interactive)
        #expect(first.sentenceRange == 51..<56)
        // The later size waits for 3 s heard, also while the two are in flight.
        let both = coverage(storing: [50..<51, 51..<56])
        #expect(planner.next(coverage: both, demand: demand(50, ladder, stayed: 2.9, played: 2.9), caps: .none) == .wait(.enoughAhead))
        #expect(planner.next(
            coverage: coverage(), demand: demand(50, ladder, stayed: 2.9, inFlight: [50..<51, 51..<56]), caps: .none)
            == .wait(.enoughAhead))
        let (later, laterPriority) = try #require(request(planner.next(coverage: both, demand: demand(50, ladder, stayed: 3, played: 3), caps: .none)))
        #expect(laterPriority == .playback)
        #expect(later.sentenceRange == 56..<106)
        #expect(later.characterCount == 1000)
    }

    /// design-2 §1.5: the 20 is skipped when the anchor sentence is already stored or in
    /// flight for the new fingerprint (an earlier speed again, or a re-anchor).
    @Test func aStoredOrInFlightAnchorSkipsTheTwenty() throws {
        let planner = planner()
        let ladder = AheadPlanner.Ladder(kind: .retune, anchorSentence: 50)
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
        let ladder = AheadPlanner.Ladder(kind: .retune, anchorSentence: 0)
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
        let retune = AheadPlanner.Ladder(kind: .retune, anchorSentence: 0)
        #expect(planner().next(coverage: coverage(), demand: demand(0, retune), caps: unverified).piece?.characterCount == 20)
    }

    /// Decision 83: a step plays once it is whole, so every step is sized to be whole before
    /// the audio planned ahead of it has played (the finish fit), never below a first piece.
    /// A step cut to a first piece because not even that fits is interactive (audio must
    /// start); after the ladder the same fit goes on.
    @Test func everyStepIsSizedToArriveWholeInTime() throws {
        let slow = LatencyModel(fixed: 2, perCharacter: 0.05)
        let planner = planner(latency: slow)
        let ladder = AheadPlanner.Ladder(kind: .start, anchorSentence: 37)
        let one = coverage(storing: [37..<42])
        // 17 s queued: the later step of 1,000 is cut to (17 − 2 − 2) / 0.05 = 260, at
        // playback class: it is whole before the queued audio has played.
        let (later, priority) = try #require(request(planner.next(coverage: one, demand: demand(37, ladder, stayed: 3, played: 3), caps: .none)))
        #expect(later.sizeLimit == 260)
        #expect(later.characterCount == 260)
        #expect(priority == .playback)
        // 0.5 s queued: not even a first piece fits, so a first piece goes, interactive.
        let (urgent, urgentPriority) = try #require(request(planner.next(
            coverage: one, demand: demand(41, ladder, stayed: 3.5, played: 3.5), caps: .none)))
        #expect(urgent.sizeLimit == 100)
        #expect(urgentPriority == .interactive)
        // At the seed (0.5 s + 10 ms a character) the same 17 s take the whole step.
        let (whole, wholePriority) = try #require(request(self.planner().next(
            coverage: one, demand: demand(37, ladder, stayed: 3, played: 3), caps: .none)))
        #expect(whole.characterCount == 1000)
        #expect(wholePriority == .playback)
        // After the ladder: 48 s queued, the next piece fits its finish inside them.
        let after = coverage(storing: [37..<42, 42..<92])
        let (next, nextPriority) = try #require(request(planner.next(
            coverage: after, demand: demand(80, ladder, stayed: 80), caps: .none)))
        #expect(nextPriority == .playback)
        #expect(next.sentenceRange.lowerBound == 92)
        #expect(next.characterCount == 880)          // (48 − 2 − 2) / 0.05
    }

    /// At 2x a retune's 20 and first-size pieces queue little audio: the later step is cut to
    /// what arrives whole before they have played, so the queue never runs dry waiting for
    /// a 1,000-character answer (10.5 s at the seed).
    @Test func atTwoTimesTheLaterStepIsCutToWhatArrivesInTime() throws {
        let planner = planner(secondsPerCharacter: 0.1)
        let ladder = AheadPlanner.Ladder(kind: .retune, anchorSentence: 50)
        // The 20 (2 s) and the first size (10 s) are stored; 9 s are left of them.
        let both = coverage(storing: [50..<51, 51..<56], secondsPerCharacter: 0.1)
        let (step, priority) = try #require(request(planner.next(
            coverage: both, demand: demand(51, ladder, stayed: 3, played: 1), caps: .none)))
        #expect(step.sentenceRange.lowerBound == 56)
        #expect(step.sizeLimit == 650)               // (9 − 2 − 0.5) / 0.01
        #expect(priority == .playback)
        // 3 s left: a first piece, interactive (a 1,000 would leave about 7.5 s of silence).
        let (late, latePriority) = try #require(request(planner.next(
            coverage: both, demand: demand(54, ladder, stayed: 9, played: 1), caps: .none)))
        #expect(late.sentenceRange.lowerBound == 56)
        #expect(late.sizeLimit == 100)
        #expect(latePriority == .interactive)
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
