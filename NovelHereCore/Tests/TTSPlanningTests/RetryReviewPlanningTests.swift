import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

// The planner's side of the findings of the three reviews of the draft-6 retry code.

private func map(_ sentences: [TTSSentence], _ pieces: [StoredPiece] = []) -> CoverageMap {
    CoverageMap(chapterIndex: 0, fingerprint: testVoice, sentences: sentences, pieces: pieces)
}

@Suite struct LowerConfigPlanningFindings {
    /// PLAN 6.7 / 9: a config that stands in for a higher one that is only rate-limited buys
    /// about 2 minutes ahead for playback and nothing else. A buffering job is refused by
    /// the planner too, should a caller ask with such caps.
    @Test func aBufferingJobIsRefusedUnderTheLowerConfigCap() {
        let sentences = novelSentences(count: 400, seed: 5)
        let planner = AheadPlanner(requestSize: 700)
        let coverage = map(sentences)
        let free = planner.nextBufferingPiece(coverage: coverage, range: 0..<400, isAudioPlaying: true, caps: .none)
        #expect(free.piece != nil)
        let capped = planner.nextBufferingPiece(
            coverage: coverage, range: 0..<400, isAudioPlaying: true,
            caps: PlanningCaps(
                maxPieceCharacters: RetryDefaults.lowerConfigPieceCharacters,
                maxAheadSeconds: RetryDefaults.lowerConfigAheadSeconds))
        #expect(capped == .wait(.aheadCapReached))
        // With nothing playing as well.
        #expect(planner.nextBufferingPiece(
            coverage: coverage, range: 0..<400, isAudioPlaying: false,
            caps: PlanningCaps(maxAheadSeconds: 120)) == .wait(.aheadCapReached))
    }
}

@Suite struct ExcludedRangeFindings {
    /// PLAN 6.7 cost table: a silent 200 is "never re-sent to the same voice; the range
    /// goes to the next config or the on-device voice". The planner plans around it.
    @Test func anExcludedRangeIsNeverPlannedAgain() throws {
        let sentences = syntheticSentences(Array(repeating: 20, count: 60))
        let planner = AheadPlanner(requestSize: 300)
        let coverage = map(sentences)
        let first = try #require(planner.next(
            coverage: coverage, demand: AheadPlanner.Demand(playheadSentence: 0, stayedSeconds: nil), caps: .none).piece)
        #expect(first.sentenceRange.lowerBound == 0)

        // That piece came back silent. Asking again gives the text after it, never it.
        let excluded = [first.sentenceRange]
        var demand = AheadPlanner.Demand(playheadSentence: 0, stayedSeconds: nil, excluded: excluded)
        var planned: [Range<Int>] = []
        for _ in 0..<4 {
            guard let piece = planner.next(coverage: coverage, demand: demand, caps: .none).piece else { break }
            #expect(!piece.sentenceRange.overlaps(first.sentenceRange))
            planned.append(piece.sentenceRange)
            demand.inFlight.append(piece.sentenceRange)
            demand.playbackRequestsInFlight = 0
        }
        #expect(planned.first?.lowerBound == first.sentenceRange.upperBound)
        #expect(planned.count >= 2)

        // It counts as audio ahead (someone else speaks it), so the levels go on past it.
        let levels = planner.levels(coverage: coverage, demand: AheadPlanner.Demand(playheadSentence: 0, excluded: excluded))
        #expect(levels.frontier == first.sentenceRange.upperBound)
        #expect(levels.storedAheadSeconds > 0)
        // Excluded everywhere: nothing is left to ask for.
        let all = AheadPlanner.Demand(playheadSentence: 0, stayedSeconds: nil, excluded: [0..<60])
        #expect(planner.next(coverage: coverage, demand: all, caps: .none).piece == nil)
        #expect(planner.wantedPriority(coverage: coverage, demand: all) == nil)
    }

    @Test func aBufferingJobAndBackfillLeaveExcludedRangesOut() throws {
        let sentences = syntheticSentences(Array(repeating: 20, count: 40))
        let planner = AheadPlanner(requestSize: 100)
        let coverage = map(sentences)
        let job = try #require(planner.nextBufferingPiece(
            coverage: coverage, range: 0..<40, excluded: [0..<7], isAudioPlaying: false, caps: .none).piece)
        #expect(job.sentenceRange.lowerBound == 7)
        #expect(planner.nextBufferingPiece(
            coverage: coverage, range: 0..<40, excluded: [0..<40], isAudioPlaying: false, caps: .none
        ) == .wait(.rangeCovered(plannedAheadSeconds: 0)))
        // Back-fill takes them with the ranges in flight.
        let back = planner.backfill(
            coverage: coverage, before: 10, previousSentencePressed: true, inFlight: [8..<10], caps: .none)
        #expect(back == .wait(.rangeCovered(plannedAheadSeconds: 0)))
    }

    /// The hand-off never asks this voice for an excluded sentence either.
    @Test func theHandoffReadsThroughAnExcludedRange() throws {
        let sentences = syntheticSentences(Array(repeating: 20, count: 40))
        let coverage = map(sentences)
        let handoff = HandoffPlanner(requestSize: 700)
        let local = HandoffPlanner.LocalPlayhead(sentence: 4, remainingSeconds: 2, secondsPerCharacter: 0.2)
        let target = try #require(handoff.target(coverage: coverage, local: local, lastCheckRoundTrip: 0.1))
        let step = handoff.step(
            coverage: coverage, local: local, lastCheckRoundTrip: 0.1, excluded: [target.startSentence..<target.startSentence + 3])
        #expect(step == .continueFrom(sentence: target.startSentence))
    }
}

@Suite struct HandoffStepFindings {
    private let sentences = syntheticSentences(Array(repeating: 20, count: 400))

    private func storedFrom(_ start: Int, _ end: Int) -> CoverageMap {
        let planner = PiecePlanner(sentences: sentences, requestSize: 700)
        return map(sentences, planner.plan(hole: start..<end).map { stored($0) })
    }

    /// PLAN 6.7 "Returning to the cloud voice": the first passed check is followed at once
    /// by the hand-off piece. Cloud audio stored 40 sentences further on is no reason to
    /// wait: the on-device voice would read the whole hole in front of it.
    @Test func aHoleInFrontOfStoredAudioStillGetsAHandoffPiece() throws {
        let coverage = storedFrom(100, 200)
        let handoff = HandoffPlanner(requestSize: 700)
        let local = HandoffPlanner.LocalPlayhead(sentence: 60, remainingSeconds: 2, secondsPerCharacter: 0.2)
        guard case .handOff(let target) = handoff.step(coverage: coverage, local: local, lastCheckRoundTrip: 0.1) else {
            Issue.record("no hand-off piece")
            return
        }
        #expect(target.startSentence == 62)
        #expect(target.piece.characterCount <= 80)
        #expect(target.piece.sentenceRange.upperBound <= 100)
        // It is the same piece `target` plans.
        #expect(target == handoff.target(coverage: coverage, local: local, lastCheckRoundTrip: 0.1))
    }

    /// When the stored audio begins where the lead points, nothing is handed off: the
    /// on-device voice gets there by itself, and the buffer is planned on from there.
    @Test func cloudAudioAtTheLeadNeedsNoHandoffPiece() {
        let handoff = HandoffPlanner(requestSize: 700)
        let local = HandoffPlanner.LocalPlayhead(sentence: 60, remainingSeconds: 2, secondsPerCharacter: 0.2)
        #expect(handoff.step(coverage: storedFrom(62, 200), local: local, lastCheckRoundTrip: 0.1) == .continueFrom(sentence: 62))
        // The same while the hand-off piece is in flight.
        #expect(handoff.step(
            coverage: map(sentences), local: local, lastCheckRoundTrip: 0.1, inFlight: [62..<66]
        ) == .continueFrom(sentence: 62))
        // One sentence before the stored audio the piece is still planned, inside the hole.
        guard case .handOff(let near) = handoff.step(coverage: storedFrom(63, 200), local: local, lastCheckRoundTrip: 0.1) else {
            Issue.record("no hand-off piece")
            return
        }
        #expect(near.piece.sentenceRange == 62..<63)
    }

    @Test func atTheEndOfTheChapterThereIsNothingToDo() {
        let handoff = HandoffPlanner(requestSize: 700)
        let local = HandoffPlanner.LocalPlayhead(sentence: 399, remainingSeconds: 1, secondsPerCharacter: 0.2)
        #expect(handoff.step(coverage: map(sentences), local: local, lastCheckRoundTrip: 0.1) == .nothing)
    }
}

@Suite struct SeekBudgetFindings {
    /// PLAN 12: seeking must "never empty the limiter" (18 starts per 60 s, PLAN 6.5).
    /// Every request sent in the minute after a seek counts against the seek budget of 15,
    /// the second piece and the ramp included, at any spacing of the seeks.
    @Test(arguments: [3.0, 4.0, 5.0, 6.0, 8.0, 12.0, 20.0])
    func seekingNeverUsesMoreThanFifteenStartsAMinute(spacing: TimeInterval) {
        var debouncer = SeekDebouncer<Int>()
        var starts: [TimeInterval] = []
        var firstStarts = 0
        var served = Set<Int>()
        var now = 0.0
        let step = 0.05
        let lastSeek = spacing * 39
        while now < lastSeek + 60 {
            let index = Int((now / spacing).rounded(.down))
            if now - TimeInterval(index) * spacing < step / 2, index < 40 { debouncer.seek(to: index, at: now) }
            // A greedy caller: it asks for a piece at every tick.
            if debouncer.mayRequest(now: now) {
                if !debouncer.hasStarted { firstStarts += 1 }
                if let ticket = debouncer.start(now: now) {
                    starts.append(now)
                    served.insert(ticket.target)
                }
            }
            now = ((now + step) * 100).rounded() / 100
        }
        // (A start is in the window until `start + 60`, as the debouncer counts it.)
        let busiest = starts.map { start in starts.count { $0 <= start && $0 + 60 > start } }.max() ?? 0
        #expect(busiest <= 15, "\(busiest) starts in a minute at \(spacing) s")
        // First pieces are not starved by follow-ups: from 4 s spacing on every seek is served.
        if spacing >= 4 { #expect(served.count == 40) }
        #expect(firstStarts >= 28)
    }

    /// Seeks 5 s apart leave 3 follow-up starts a minute (15 − 60 / 5); 8 s apart 7.
    @Test func followUpPiecesGetWhatTheSeeksLeaveFree() {
        func followUps(spacing: TimeInterval) -> Int {
            var debouncer = SeekDebouncer<Int>()
            var count = 0
            var now = 0.0
            while now < 240 {
                let index = Int((now / spacing).rounded(.down))
                if now - TimeInterval(index) * spacing < 0.025 { debouncer.seek(to: index, at: now) }
                if debouncer.mayRequest(now: now) {
                    let wasStarted = debouncer.hasStarted
                    if debouncer.start(now: now) != nil, wasStarted, now >= 120, now < 180 { count += 1 }
                }
                now = ((now + 0.05) * 100).rounded() / 100
            }
            return count
        }
        #expect(followUps(spacing: 3) == 0)
        #expect(followUps(spacing: 5) == 3)
        #expect((6...7).contains(followUps(spacing: 8)))
    }

    /// A seek the listener stays at is not held back: its second piece is due later than
    /// the budget asks, and after a minute the budget is not asked at all.
    @Test func aSingleSeekIsNotHeldBack() {
        var debouncer = SeekDebouncer<Int>()
        debouncer.seek(to: 1, at: 100)
        #expect(debouncer.start(now: 100.6) != nil)
        // Audio from about 101.7; 3 s of playback later the second piece.
        #expect(debouncer.mayRequest(now: 104.7))
        #expect(debouncer.start(now: 104.7) != nil)
        #expect(debouncer.mayRequest(now: 106))
        #expect(debouncer.start(now: 106) != nil)
        for time in stride(from: 108.0, to: 160, by: 6) { #expect(debouncer.start(now: time) != nil) }
        #expect(debouncer.mayRequest(now: 200))
    }

    @Test func seeksKeepComingOnlyDuringARun() {
        var debouncer = SeekDebouncer<Int>()
        debouncer.seek(to: 1, at: 0)
        debouncer.seek(to: 2, at: 3)
        #expect(!debouncer.seeksKeepComing(now: 3))
        debouncer.seek(to: 3, at: 6)
        #expect(debouncer.seeksKeepComing(now: 6))
        #expect(debouncer.seeksKeepComing(now: 15.9))
        #expect(!debouncer.seeksKeepComing(now: 16))       // stayed 10 s: an ordinary place
    }
}

@Suite struct RapidFirstPieceFindings {
    /// PLAN 12 lets 20 seeks buy at most 4,000 counted characters. While seeks keep coming
    /// the first piece is at most 100 characters, whatever the voice's first request size
    /// (design-2 §2.1 lets it go to 500; build 1 sized it by listening time, 180 at 3x).
    @Test func whileSeeksKeepComingTheFirstPieceIsSmallWhateverTheFirstRequestSize() throws {
        let sentences = syntheticSentences(Array(repeating: 20, count: 200))
        let coverage = map(sentences)
        let large = AheadPlanner(policy: BufferPolicy(secondsPerCharacter: 0.2, firstRequestCharacters: 180), requestSize: 700)
        #expect(large.policy.firstPieceCharacters == 180)
        let staying = try #require(large.next(
            coverage: coverage, demand: AheadPlanner.Demand(playheadSentence: 50, stayedSeconds: 0), caps: .none).piece)
        #expect(staying.characterCount == 180)
        let seeking = try #require(large.next(
            coverage: coverage,
            demand: AheadPlanner.Demand(playheadSentence: 50, stayedSeconds: 0, seeksKeepComing: true), caps: .none).piece)
        #expect(seeking.characterCount == SeekBuyingDefaults.rapidFirstPieceCharacters)
        #expect(SeekBuyingDefaults.rapidFirstPieceCharacters == 100)
        // At the default first request size (100) nothing changes, at any speed.
        for speed in [0.5, 1.0, 2.0] {
            let planner = AheadPlanner(policy: BufferPolicy(secondsPerCharacter: 0.2 / speed), requestSize: 700)
            let demand = AheadPlanner.Demand(playheadSentence: 50, stayedSeconds: 0)
            var rapid = demand
            rapid.seeksKeepComing = true
            #expect(planner.next(coverage: coverage, demand: demand, caps: .none)
                == planner.next(coverage: coverage, demand: rapid, caps: .none))
        }
    }
}
