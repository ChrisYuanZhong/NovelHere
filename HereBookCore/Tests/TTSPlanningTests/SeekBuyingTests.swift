import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

// PLAN 6.2 (draft 6): seek debounce and "buy in proportion to how long you stay".

@Suite struct SeekDebouncerTests {
    @Test func noRequestUntilTheTargetHasBeenStableFor600Milliseconds() {
        var debouncer = SeekDebouncer<Int>()
        #expect(debouncer.readyTime(now: 0) == nil)
        #expect(!debouncer.mayRequest(now: 0))
        #expect(debouncer.start(now: 0) == nil)

        debouncer.seek(to: 7, at: 100)
        #expect(debouncer.debounceSeconds == 0.6)
        #expect(debouncer.readyTime(now: 100) == 100.6)
        #expect(!debouncer.mayRequest(now: 100.59))
        #expect(debouncer.start(now: 100.59) == nil)
        #expect(debouncer.mayRequest(now: 100.6))
        let ticket = debouncer.start(now: 100.6)
        #expect(ticket?.target == 7)
        #expect(debouncer.hasStarted)
        // Later pieces for the same target are not debounced again, but they come out of
        // the seek budget (rewritten: they used to be free at once): the first of them
        // may go when one seek per 60 / 14 s would still leave it room.
        #expect(debouncer.readyTime(now: 100.61) == 100 + 60.0 / 14)
        #expect(!debouncer.mayRequest(now: 104.2))
        #expect(debouncer.mayRequest(now: 104.3))
        #expect(debouncer.start(now: 130) == ticket)
        // Later than 60 s after the seek the budget is not asked at all.
        #expect(debouncer.readyTime(now: 161) == 100.6)
    }

    @Test func theDebounceIsOneAndAHalfSecondsFromTheThirdSeekWithinTenSeconds() {
        var debouncer = SeekDebouncer<Int>()
        debouncer.seek(to: 1, at: 0)
        #expect(debouncer.debounceSeconds == 0.6)
        debouncer.seek(to: 2, at: 4)
        #expect(debouncer.debounceSeconds == 0.6)
        debouncer.seek(to: 3, at: 8)          // third within 10 s
        #expect(debouncer.debounceSeconds == 1.5)
        #expect(debouncer.readyTime(now: 8) == 9.5)
        #expect(!debouncer.mayRequest(now: 9.4))
        #expect(debouncer.mayRequest(now: 9.5))
        debouncer.seek(to: 4, at: 12)         // seeks at 4, 8, 12: still three within 10 s
        #expect(debouncer.debounceSeconds == 1.5)
        debouncer.seek(to: 5, at: 30)         // a calm seek later
        #expect(debouncer.debounceSeconds == 0.6)
        debouncer.seek(to: 6, at: 39.9)
        #expect(debouncer.debounceSeconds == 0.6)
        debouncer.seek(to: 7, at: 40.1)       // 30 is more than 10 s ago: only two
        #expect(debouncer.debounceSeconds == 0.6)
    }

    @Test func supersededRequestsNotYetSentAreDropped() {
        var debouncer = SeekDebouncer<String>()
        let first = debouncer.seek(to: "chapter 3", at: 0)
        #expect(debouncer.isCurrent(first))
        let second = debouncer.seek(to: "chapter 4", at: 0.3)
        #expect(!debouncer.isCurrent(first))
        #expect(debouncer.isCurrent(second))
        // The clock restarts with the new target.
        #expect(!debouncer.mayRequest(now: 0.6))
        #expect(abs((debouncer.readyTime(now: 0.6) ?? 0) - 0.9) < 1e-9)
        #expect(!debouncer.mayRequest(now: 0.89))
        // A ticket taken for a target is superseded by the next seek as well.
        let sent = debouncer.start(now: 0.91)
        #expect(sent == second)
        debouncer.seek(to: "chapter 5", at: 5)
        #expect(sent.map(debouncer.isCurrent) == false)
        #expect(!debouncer.hasStarted)
        debouncer.clear()
        #expect(debouncer.target == nil)
        #expect(!debouncer.mayRequest(now: 100))
    }

    @Test func seekingToTheCurrentTargetAgainDoesNotRestartTheClock() {
        var debouncer = SeekDebouncer<Int>()
        let ticket = debouncer.seek(to: 9, at: 0)
        #expect(debouncer.seek(to: 9, at: 0.5) == ticket)
        #expect(debouncer.readyTime(now: 0.5) == 0.6)
        #expect(debouncer.debounceSeconds == 0.6)
        debouncer.seek(to: 9, at: 0.55)
        debouncer.seek(to: 9, at: 0.58)       // not "three seeks": the target never moved
        #expect(debouncer.mayRequest(now: 0.6))
    }

    /// PLAN 6.2: five quick "下一章" presses cause at most one request.
    @Test func fiveQuickNextChapterPressesCauseAtMostOneRequest() {
        var debouncer = SeekDebouncer<TextPosition>()
        var sent: [SeekDebouncer<TextPosition>.Ticket] = []
        var planned: [SeekDebouncer<TextPosition>.Ticket] = []
        let presses = [0.0, 0.2, 0.4, 0.6, 0.8]
        var now = 0.0
        var firstReady: TimeInterval?
        while now <= 10 {
            for (index, press) in presses.enumerated() where abs(press - now) < 1e-9 {
                planned.append(debouncer.seek(to: TextPosition(chapterIndex: 11 + index), at: now))
            }
            if !debouncer.hasStarted {
                if sent.isEmpty { firstReady = debouncer.readyTime(now: now) }
                if let ticket = debouncer.start(now: now) { sent.append(ticket) }
            }
            now = (now * 100 + 5).rounded() / 100
        }
        #expect(sent.count == 1)
        #expect(sent.first?.target == TextPosition(chapterIndex: 15))
        #expect(planned.filter(debouncer.isCurrent).count == 1)
        // The fifth press was the third within 10 s: 1.5 s after it. (Read before the
        // request is sent: afterward `readyTime` is about follow-up pieces.)
        #expect(debouncer.debounceSeconds == 1.5)
        #expect(firstReady == 2.3)
    }

    /// Not in PLAN 6.2; needed for PLAN 12 ("20 seeks ... never empty the limiter").
    @Test func seekStartsAreLimitedPerRollingMinute() {
        var debouncer = SeekDebouncer<Int>()
        var starts: [TimeInterval] = []
        // A seek every 2 s for two minutes, each stable long enough to be sent.
        for index in 0..<60 {
            let time = Double(index) * 2
            debouncer.seek(to: index, at: time)
            let ready = debouncer.readyTime(now: time + 1.5)!
            if ready <= time + 1.99, debouncer.start(now: max(ready, time + 1.5)) != nil {
                starts.append(max(ready, time + 1.5))
            }
        }
        #expect(SeekBuyingDefaults.maxSeekStartsPerMinute == 15)
        for first in starts.indices {
            #expect(starts[first...].prefix { $0 - starts[first] < 60 }.count <= 15)
        }
        #expect(starts.count >= 29)             // about 15 a minute still go through
    }

    @Test func aHeldSeekStartGoesOutWhenTheWindowHasRoom() {
        var debouncer = SeekDebouncer<Int>(configuration: .init(maxStartsPerWindow: 3))
        for index in 0..<3 {
            debouncer.seek(to: index, at: Double(index) * 20)
            #expect(debouncer.start(now: Double(index) * 20 + 0.6) != nil)     // starts at 0.6, 20.6, 40.6
        }
        debouncer.seek(to: 3, at: 50)
        #expect(debouncer.readyTime(now: 50.6) == 60.6)        // when the start at 0.6 is 60 s old
        #expect(debouncer.start(now: 55) == nil)
        #expect(debouncer.start(now: 60.6)?.target == 3)
        // One that is superseded while held is never sent.
        debouncer.seek(to: 4, at: 61)
        #expect(debouncer.readyTime(now: 61) == 80.6)
        let held = debouncer.seek(to: 4, at: 61)
        debouncer.seek(to: 5, at: 62)
        #expect(!debouncer.isCurrent(held))
    }
    /// Not in PLAN 6.2 either. While seeks keep coming, the first requests of two seeks are
    /// 4 s apart (60 s / 15), so a long run is served evenly and the seek the listener
    /// finally stays at is not left waiting behind a used-up budget.
    @Test func whileSeeksKeepComingTheirFirstRequestsAreFourSecondsApart() {
        #expect(SeekBuyingDefaults.rapidSeekStartSpacingSeconds == 4)
        var debouncer = SeekDebouncer<Int>()
        var starts: [TimeInterval] = []
        var served: [Int] = []
        // 20 seeks 3 s apart; each is sent when ready, unless the next seek comes first.
        for index in 0..<20 {
            let time = Double(index) * 3
            debouncer.seek(to: index, at: time)
            let ready = debouncer.readyTime(now: time)!
            guard index == 19 || ready < time + 3 else { continue }
            #expect(debouncer.start(now: ready) != nil)
            starts.append(ready)
            served.append(index)
        }
        // The first two are not yet "rapid"; from the third on the spacing applies.
        #expect(Array(starts.prefix(4)) == [0.6, 3.6, 7.6, 11.6])
        #expect(zip(starts.dropFirst(2), starts.dropFirst()).allSatisfy { $0 - $1 >= 4 - 1e-9 })
        // About three in four are served, spread over the whole run, the last one included.
        #expect(served == [0, 1, 2, 3, 5, 6, 8, 9, 11, 12, 14, 15, 17, 18, 19])
        #expect(served.last == 19)
        #expect(zip(served.dropFirst(), served).allSatisfy { $0 - $1 <= 2 })
        // The seek that is stayed at waits at most the spacing.
        #expect(starts.last! - 57 <= 4)
        for first in starts.indices {
            #expect(starts[first...].prefix { $0 - starts[first] < 60 }.count <= 15)
        }
    }

    @Test func twoSeeksInARowAreNotSpacedOut() {
        var debouncer = SeekDebouncer<Int>()
        debouncer.seek(to: 1, at: 0)
        #expect(debouncer.start(now: 0.6) != nil)
        // A second seek 2 s later is not "three within 10 s": only the debounce applies.
        debouncer.seek(to: 2, at: 2)
        #expect(debouncer.readyTime(now: 2) == 2.6)
        #expect(debouncer.start(now: 2.6) != nil)
        // The third is: 1.5 s after it, and 4 s after the previous first request.
        debouncer.seek(to: 3, at: 4)
        #expect(debouncer.readyTime(now: 4) == 6.6)
        #expect(debouncer.start(now: 6.6) != nil)
        // Later pieces for a target that has started wait for room in the seek budget
        // (rewritten: they used to be free at once). Seeks 2 s apart leave none; the
        // listener must have stayed 60 / 14 s for the first follow-up piece.
        #expect(!debouncer.mayRequest(now: 6.7))
        #expect(debouncer.readyTime(now: 6.7) == 4 + 60.0 / 14)
        #expect(debouncer.mayRequest(now: 8.3))
        // Once the seeking has stopped for 10 s, a seek is an ordinary one again.
        debouncer.seek(to: 4, at: 30)
        #expect(debouncer.readyTime(now: 30) == 30.6)
    }
}

// MARK: - The stages, rule by rule

/// F1 of design-2 §2.6: a Play or a retune is not debounced; only the budget of seek starts
/// holds it, and a retune's starts count in that budget whenever they come.
@Suite struct PlayAndRetuneDebounceTests {
    @Test func aPlayGoesAtOnceWhereASeekWaitsForTheDebounce() {
        var debouncer = SeekDebouncer<Int>()
        debouncer.seek(to: 4, at: 100)
        #expect(!debouncer.mayRequest(now: 100))
        #expect(debouncer.budgetAllows(now: 100))
        #expect(debouncer.budgetReadyTime(now: 100) == 100)
        // Recorded as the seek's first start, without waiting.
        let ticket = debouncer.start(now: 100, bypassingDebounce: true)
        #expect(ticket?.target == 4)
        #expect(debouncer.hasStarted)
        // Without the bypass nothing may go before the debounce ends.
        var plain = SeekDebouncer<Int>()
        plain.seek(to: 4, at: 100)
        #expect(plain.start(now: 100) == nil)
    }

    @Test func playsAndRetunesShareTheBudgetOfSeekStarts() {
        var debouncer = SeekDebouncer<Int>()
        debouncer.seek(to: 1, at: 0)
        // Long after the seek, a playback start is the playback's own: it does not count ...
        _ = debouncer.start(now: 100, bypassingDebounce: true)
        // ... but a retune's ladder steps do, whenever they come.
        for index in 0..<14 {
            #expect(debouncer.budgetAllows(now: 200 + Double(index)))
            _ = debouncer.start(now: 200 + Double(index), bypassingDebounce: true, countsTowardBudget: true)
        }
        // 14 retune steps and nothing else in the last minute: one more fits, then none.
        #expect(debouncer.budgetAllows(now: 214))
        _ = debouncer.start(now: 214, bypassingDebounce: true, countsTowardBudget: true)
        #expect(!debouncer.budgetAllows(now: 214.5))
        // Room comes back when the oldest leaves the window.
        #expect(debouncer.budgetReadyTime(now: 214.5) == 260)
        #expect(debouncer.budgetAllows(now: 260))
        // A seek now finds the budget used by the retunes: its first request waits too.
        debouncer.seek(to: 2, at: 230)
        #expect(debouncer.readyTime(now: 230) == 260)
    }
}

@Suite struct StagedBuyingTests {
    /// 400 sentences of 20 characters in one paragraph; 0.2 s per character, so a sentence is 4 s.
    static let sentences = syntheticSentences(Array(repeating: 20, count: 400))

    /// Audio made at `speed` (design-2 §1.7): 0.2 s per character at 1x, 0.1 at 2x.
    private func planner(speed: Double = 1, requestSize: Int = 700, ahead: Int = 10, latency: LatencyModel = .seed) -> AheadPlanner {
        AheadPlanner(
            policy: BufferPolicy(
                settings: BufferSettings(aheadMinutes: ahead), synthesisSpeed: speed, secondsPerCharacter: 0.2 / speed),
            requestSize: requestSize, latency: latency)
    }

    private func coverage(storing ranges: [Range<Int>] = [], speed: Double = 1) -> CoverageMap {
        let whole = PiecePlanner(sentences: Self.sentences, requestSize: 1000)
        let pieces = ranges.flatMap { whole.plan(hole: $0) }.map { stored($0, secondsPerCharacter: 0.2 / speed) }
        return CoverageMap(chapterIndex: 0, fingerprint: testVoice, sentences: Self.sentences, pieces: pieces)
    }

    private func request(_ decision: AheadPlanner.Decision, sourceLocation: SourceLocation = #_sourceLocation) -> (PlannedPiece, PlanningPriority)? {
        guard case .request(let piece, let priority) = decision else {
            Issue.record("expected a request, got \(decision)", sourceLocation: sourceLocation)
            return nil
        }
        return (piece, priority)
    }

    /// design-2 §2.1, §2.3: the first piece is the voice's first request size (100 by
    /// default) at every speed, not 12 s of listening.
    @Test func atOnceOnePieceOfTheFirstRequestSizeStartingExactlyAtTheTarget() throws {
        for speed in [0.5, 1.0, 2.0] {
            let decision = planner(speed: speed).next(
                coverage: coverage(), demand: .init(playheadSentence: 37, stayedSeconds: 0), caps: .none)
            let (piece, priority) = try #require(request(decision))
            #expect(priority == .interactive)
            #expect(piece.sentenceRange == 37..<42)
            #expect(piece.characterCount == 100)
            #expect(piece.sizeLimit == 100)
            #expect(countedCharacters(piece) == 240)
        }
        // The voice's own first request size.
        var custom = planner()
        custom.policy.firstRequestCharacters = 200
        #expect(custom.next(coverage: coverage(), demand: .init(playheadSentence: 0, stayedSeconds: 0), caps: .none)
            .piece?.characterCount == 200)
        // Never above the request size (the later size).
        let small = planner(requestSize: 60).next(coverage: coverage(), demand: .init(playheadSentence: 0, stayedSeconds: 0), caps: .none)
        #expect(small.piece?.characterCount == 60)
    }

    /// PLAN 6.2: "The same rule applies after a voice switch."
    @Test func aVoiceSwitchStartsTheStagesAgain() throws {
        // Ten minutes are stored for one voice; the listener switches to another.
        let whole = PiecePlanner(sentences: Self.sentences, requestSize: 1000)
        let pieces = whole.plan(hole: 37..<187).map { stored($0) }
        let old = CoverageMap(chapterIndex: 0, fingerprint: testVoice, sentences: Self.sentences, pieces: pieces)
        let new = CoverageMap(chapterIndex: 0, fingerprint: otherVoice, sentences: Self.sentences, pieces: pieces)
        #expect(planner().next(coverage: old, demand: .init(playheadSentence: 37), caps: .none) == .wait(.enoughAhead))
        // The stay clock restarts: one first piece at the playhead, then nothing for 3 s.
        let (piece, priority) = try #require(request(planner().next(coverage: new, demand: .init(playheadSentence: 37, stayedSeconds: 0), caps: .none)))
        #expect(priority == .interactive)
        #expect(piece.sentenceRange == 37..<42)
        let flying = AheadPlanner.Demand(playheadSentence: 37, stayedSeconds: 0, inFlight: [37..<42], playbackRequestsInFlight: 1)
        #expect(planner().next(coverage: new, demand: flying, caps: .none) == .wait(.enoughAhead))
    }

    /// A seek into stored audio buys nothing until the stay has earned more than is there.
    @Test func aSeekIntoStoredAudioCostsNothing() {
        let stored = coverage(storing: [37..<60])        // 92 s
        for stayed in stride(from: 0.0, through: 18, by: 1.5) {
            let sentence = Int(stayed / 4)
            let demand = AheadPlanner.Demand(
                playheadSentence: 37 + sentence, playheadAudioOffset: stayed - Double(sentence) * 4, stayedSeconds: stayed)
            #expect(planner().next(coverage: stored, demand: demand, caps: .none) == .wait(.enoughAhead))
        }
        // 92 − t < 4 t from t = 18.4.
        #expect(planner().next(coverage: stored, demand: .init(playheadSentence: 41, playheadAudioOffset: 3, stayedSeconds: 19), caps: .none).piece?.sentenceRange.lowerBound == 60)
    }

    @Test func nothingMoreIsBoughtInTheFirstThreeSecondsAtTheNewPlace() {
        let planner = planner()
        // The first piece is in flight, then stored and playing.
        let flying = AheadPlanner.Demand(playheadSentence: 37, stayedSeconds: 0, inFlight: [37..<40], playbackRequestsInFlight: 1)
        #expect(planner.next(coverage: coverage(), demand: flying, caps: .none) == .wait(.enoughAhead))
        let stored = coverage(storing: [37..<40])
        for stayed in stride(from: 0.0, to: 3.0, by: 0.25) {
            let demand = AheadPlanner.Demand(playheadSentence: 37, playheadAudioOffset: stayed, stayedSeconds: stayed)
            #expect(planner.next(coverage: stored, demand: demand, caps: .none) == .wait(.enoughAhead))
        }
    }

    @Test func afterThreeSecondsASecondPieceOfAtMost150To300Characters() throws {
        // 1x: 9 s are queued; 150 characters need 2 s; limit 150 -> 7 sentences.
        let stored = coverage(storing: [37..<40])
        let demand = AheadPlanner.Demand(playheadSentence: 37, playheadAudioOffset: 3, stayedSeconds: 3)
        let (second, priority) = try #require(request(planner().next(coverage: stored, demand: demand, caps: .none)))
        #expect(priority == .playback)
        #expect(second.sentenceRange == 40..<47)
        #expect(second.sizeLimit == 150)
        #expect(second.characterCount == 140)

        // 2x: 9 s are queued (a sentence is 2 s); the second piece up to 300 characters.
        let fast = coverage(storing: [37..<43], speed: 2)
        let fastDemand = AheadPlanner.Demand(playheadSentence: 38, playheadAudioOffset: 1, stayedSeconds: 3)
        let (fastSecond, _) = try #require(request(planner(speed: 2).next(coverage: fast, demand: fastDemand, caps: .none)))
        #expect(fastSecond.sentenceRange == 43..<58)
        #expect(fastSecond.characterCount == 300)
        // 3x: still 300.
        let fastest = coverage(storing: [37..<46], speed: 3)
        let fastestDemand = AheadPlanner.Demand(playheadSentence: 39, playheadAudioOffset: 1.0 / 3, stayedSeconds: 3)
        #expect(planner(speed: 3).next(coverage: fastest, demand: fastestDemand, caps: .none).piece?.characterCount == 300)
        // Never above the request size.
        #expect(planner(requestSize: 100).next(coverage: stored, demand: demand, caps: .none).piece?.characterCount == 100)
    }

    /// "sized so its expected latency fits inside the audio already queued minus a 2 s margin".
    @Test func theSecondPieceFitsItsLatencyInsideTheQueuedAudio() throws {
        // The first piece (100 characters, 20 s) is stored and 3 s of it have been played:
        // 17 s are queued.
        let stored = coverage(storing: [37..<42])
        let demand = AheadPlanner.Demand(playheadSentence: 37, playheadAudioOffset: 3, stayedSeconds: 3)
        let cases: [(LatencyModel, Int)] = [
            (.seed, 140),                                           // (17 − 2 − 0.5) / 0.010 = 1,450 -> 150
            (LatencyModel(fixed: 2, perCharacter: 0.02), 140),      // 650 -> 150
            (LatencyModel(fixed: 8, perCharacter: 0.05), 140),      // (17 − 2 − 8) / 0.05 = 140
            (LatencyModel(fixed: 9, perCharacter: 0.05), 120),      // 120
            (LatencyModel(fixed: 9.5, perCharacter: 0.05), 100),    // 110 -> five sentences
        ]
        for (latency, expected) in cases {
            let (piece, priority) = try #require(request(planner(latency: latency).next(coverage: stored, demand: demand, caps: .none)))
            #expect(priority == .playback)
            #expect(piece.sentenceRange.lowerBound == 42)
            #expect(piece.characterCount == expected)
            #expect(latency.expectedFinish(characters: piece.characterCount) <= 17 - 2 + 1e-9)
        }
        // When so little is queued that not even a first piece would arrive 2 s early, audio
        // must simply start again: a first piece, at interactive priority.
        for latency in [LatencyModel(fixed: 14.5, perCharacter: 0.01), LatencyModel(fixed: 20, perCharacter: 0.05)] {
            let (piece, priority) = try #require(request(planner(latency: latency).next(coverage: stored, demand: demand, caps: .none)))
            #expect(priority == .interactive)
            #expect(piece.sentenceRange == 42..<47)
        }
    }

    @Test func thenTheAheadTargetIsFourTimesTheTimeStayed() throws {
        let planner = planner()
        // 60 + 140 characters are stored: 40 s of audio from sentence 37.
        let stored = coverage(storing: [37..<47])
        func demand(_ stayed: TimeInterval) -> AheadPlanner.Demand {
            // 4 s per sentence at 1x.
            let sentence = Int(stayed / 4)
            return .init(playheadSentence: 37 + sentence, playheadAudioOffset: stayed - Double(sentence) * 4, stayedSeconds: stayed)
        }
        // 40 − t >= 4 t until t = 8.
        for stayed in [3.0, 5, 7.9] {
            #expect(planner.next(coverage: stored, demand: demand(stayed), caps: .none) == .wait(.enoughAhead))
        }
        let (third, priority) = try #require(request(planner.next(coverage: stored, demand: demand(8.5), caps: .none)))
        #expect(priority == .playback)
        #expect(third.sentenceRange.lowerBound == 47)
        // Worth at most half the target (17 s = 85 characters), and at least a second piece.
        #expect(third.sizeLimit == 150)
        #expect(third.characterCount == 140)

        // Staying longer with the same store: the piece grows with the target, up to the request size.
        #expect(planner.next(coverage: stored, demand: demand(20), caps: .none).piece?.sizeLimit == 200)     // 40 s
        #expect(planner.next(coverage: stored, demand: demand(30), caps: .none).piece?.sizeLimit == 300)     // 60 s
        #expect(self.planner(requestSize: 250).next(coverage: stored, demand: demand(30), caps: .none).piece?.sizeLimit == 250)
    }

    @Test func afterTheRampTheNormalRulesApply() throws {
        let planner = planner()
        // 200 s stored from the playhead; playback has run 80 s: the 5-minute figure is wanted
        // at playback priority and the user's size.
        let near = coverage(storing: [100..<150])
        let (piece, priority) = try #require(request(planner.next(
            coverage: near, demand: .init(playheadSentence: 100, stayedSeconds: 80), caps: .none)))
        #expect(priority == .playback)
        #expect(piece.sentenceRange == 150..<185)
        #expect(piece.characterCount == 700)
        // The same with no stay clock at all (long-settled playback).
        #expect(planner.next(coverage: near, demand: .init(playheadSentence: 100), caps: .none).piece == piece)

        // 320 s stored: the first 5 minutes are there; the rest of the 10 minutes is download class.
        let far = coverage(storing: [100..<180])
        let (farPiece, farPriority) = try #require(request(planner.next(coverage: far, demand: .init(playheadSentence: 100), caps: .none)))
        #expect(farPriority == .download)
        #expect(farPiece.sentenceRange == 180..<215)
        // ... but not while the listener has stayed under 75 s.
        #expect(planner.next(coverage: far, demand: .init(playheadSentence: 100, stayedSeconds: 60), caps: .none) == .wait(.enoughAhead))
        // 10 minutes stored: nothing.
        let full = coverage(storing: [100..<250])
        #expect(planner.next(coverage: full, demand: .init(playheadSentence: 100), caps: .none) == .wait(.enoughAhead))
        // The rest of the chapter stored: the caller goes on in the next chapter.
        let tail = coverage(storing: [380..<400])
        if case .wait(.rangeCovered(let ahead)) = planner.next(coverage: tail, demand: .init(playheadSentence: 380), caps: .none) {
            #expect(abs(ahead - 80) < 1e-6)
        } else {
            Issue.record("expected the chapter to be reported as covered")
        }
        // ... where what is already ahead counts.
        let next = planner.next(coverage: coverage(), demand: .init(playheadSentence: 0, aheadSecondsBefore: 80), caps: .none)
        #expect(next.piece?.characterCount == 700)
        #expect(planner.next(coverage: coverage(), demand: .init(playheadSentence: 0, aheadSecondsBefore: 600), caps: .none) == .wait(.enoughAhead))
    }

    @Test func downloadClassRequestsObeyTheirOwnLimits() {
        let planner = planner()
        let far = coverage(storing: [100..<180])
        func demand(downloads: Int, playing: Bool) -> AheadPlanner.Demand {
            .init(playheadSentence: 100, downloadRequestsInFlight: downloads, isAudioPlaying: playing)
        }
        #expect(planner.next(coverage: far, demand: demand(downloads: 0, playing: true), caps: .none).piece != nil)
        #expect(planner.next(coverage: far, demand: demand(downloads: 1, playing: true), caps: .none) == .wait(.inFlightLimit))
        #expect(planner.next(coverage: far, demand: demand(downloads: 1, playing: false), caps: .none).piece != nil)
        #expect(planner.next(coverage: far, demand: demand(downloads: 2, playing: false), caps: .none) == .wait(.inFlightLimit))
        // Careful mode, not healthy, Wi-Fi only without Wi-Fi: the far part waits.
        let paused = PlanningCaps(allowsDownloads: false)
        #expect(planner.next(coverage: far, demand: demand(downloads: 0, playing: true), caps: paused) == .wait(.downloadsPaused))
        // The near part is not a download.
        #expect(planner.next(coverage: coverage(storing: [100..<150]), demand: .init(playheadSentence: 100), caps: paused).piece != nil)
    }

    @Test func playbackRequestsInFlightFollowPlan63() {
        func demand(_ inFlight: [Range<Int>]) -> AheadPlanner.Demand {
            .init(playheadSentence: 100, inFlight: inFlight, playbackRequestsInFlight: inFlight.count)
        }
        // Steady state with a 5-minute setting: 200 s stored, 100 s short. One in flight.
        let five = planner(ahead: 5)
        let steady = coverage(storing: [100..<150])
        #expect(five.next(coverage: steady, demand: demand([]), caps: .none).piece?.sentenceRange == 150..<185)
        #expect(five.next(coverage: steady, demand: demand([300..<305]), caps: .none) == .wait(.inFlightLimit))
        // With a 10-minute setting the same store is over 2 minutes short: a second request.
        let ten = planner()
        #expect(ten.next(coverage: steady, demand: demand([300..<305]), caps: .none).piece?.sentenceRange == 150..<185)
        #expect(ten.next(coverage: steady, demand: demand([300..<305, 310..<315]), caps: .none) == .wait(.inFlightLimit))
        // With the frontier piece in flight 340 s are planned: nothing more at playback
        // priority, only the far part, which is a download.
        if case .request(let piece, let priority) = ten.next(coverage: steady, demand: demand([150..<185]), caps: .none) {
            #expect(priority == .download)
            #expect(piece.sentenceRange.lowerBound == 185)
        } else {
            Issue.record("expected the far part to be planned")
        }

        // Below low water (40 s stored): a second request may join the first, not a third.
        let low = coverage(storing: [100..<110])
        #expect(five.next(coverage: low, demand: demand([110..<120]), caps: .none).piece?.sentenceRange == 120..<155)
        #expect(five.next(coverage: low, demand: demand([110..<120, 120..<130]), caps: .none) == .wait(.inFlightLimit))
        // An interactive request adds one: the playhead itself is a hole.
        let hole = AheadPlanner.Demand(playheadSentence: 100, inFlight: [200..<210, 300..<310], playbackRequestsInFlight: 2)
        #expect(five.next(coverage: coverage(), demand: hole, caps: .none).piece?.sentenceRange == 100..<105)
        var three = hole
        three.playbackRequestsInFlight = 3
        #expect(five.next(coverage: coverage(), demand: three, caps: .none) == .wait(.inFlightLimit))
    }

    /// PLAN 6.7 rule 3: caps from the health state override the ramp and the in-flight numbers.
    @Test func theCallersCapsOverrideTheRamp() throws {
        let rule3 = PlanningCaps(maxPieceCharacters: 80, maxRequestsInFlight: 1, allowsDownloads: false)
        // Cold start would buy the first request size (100); outside healthy it is 80.
        let cold = planner(speed: 3).next(coverage: coverage(), demand: .init(playheadSentence: 37, stayedSeconds: 0), caps: rule3)
        #expect(cold.piece?.characterCount == 80)
        #expect(cold.piece?.sizeLimit == 80)
        // "no larger than what the last response delivered": the caller lowers the cap.
        let delivered = PlanningCaps(maxPieceCharacters: 40, maxRequestsInFlight: 1)
        #expect(planner().next(coverage: coverage(), demand: .init(playheadSentence: 37, stayedSeconds: 0), caps: delivered).piece?.characterCount == 40)
        // One request in flight, even for a seek into a hole, and even below low water.
        let busy = AheadPlanner.Demand(playheadSentence: 37, stayedSeconds: 0, inFlight: [200..<204], playbackRequestsInFlight: 1)
        #expect(planner().next(coverage: coverage(), demand: busy, caps: rule3) == .wait(.inFlightLimit))
        #expect(planner().next(coverage: coverage(), demand: busy, caps: .none).piece != nil)
        let download = AheadPlanner.Demand(playheadSentence: 37, stayedSeconds: 0, downloadRequestsInFlight: 1)
        #expect(planner().next(coverage: coverage(), demand: download, caps: rule3) == .wait(.inFlightLimit))
        // The second and later pieces are capped too.
        let stored = coverage(storing: [37..<40])
        let second = planner().next(
            coverage: stored, demand: .init(playheadSentence: 37, playheadAudioOffset: 3, stayedSeconds: 3), caps: rule3)
        #expect(second.piece?.characterCount == 80)
        let settled = planner().next(coverage: coverage(storing: [100..<150]), demand: .init(playheadSentence: 100), caps: rule3)
        #expect(settled.piece?.characterCount == 80)
    }

    /// Rule 4: no piece above the size ceiling, in any stage.
    @Test func theSizeCeilingIsNeverExceeded() {
        let demands: [AheadPlanner.Demand] = [
            .init(playheadSentence: 0, stayedSeconds: 0),          // cold start: the first piece
            .init(playheadSentence: 46, stayedSeconds: 3),         // the second piece
            .init(playheadSentence: 37, stayedSeconds: 30),        // the growing target
            .init(playheadSentence: 37, stayedSeconds: 80),        // settled, the user's size
            .init(playheadSentence: 37),
        ]
        for ceiling in [80, 100, 175, 350, 500] {
            let caps = PlanningCaps(sizeCeiling: ceiling)
            for speed in [1.0, 2, 3] {
                let stored = coverage(storing: [37..<47], speed: speed)
                var sizes: [Int] = []
                for demand in demands {
                    let map = demand.playheadSentence == 0 ? coverage() : stored
                    let piece = planner(speed: speed).next(coverage: map, demand: demand, caps: caps).piece
                    #expect(piece != nil)
                    #expect((piece?.characterCount ?? .max) <= ceiling)
                    #expect((piece?.sizeLimit ?? .max) <= ceiling)
                    sizes.append(piece?.sizeLimit ?? 0)
                }
                // The ceiling is what limits the settled size.
                #expect(sizes.last == ceiling)
            }
        }
    }

    /// `wantedPriority` is what the caller tells the gate before it has a permit: the class
    /// of the next request, or nil when nothing is wanted. It is the stage `next` plans for.
    @Test func wantedPriorityIsTheStageNextPlansFor() {
        let sentences = syntheticSentences(Array(repeating: 20, count: 400))
        let planner = AheadPlanner(requestSize: 700)
        let whole = PiecePlanner(sentences: sentences, requestSize: 1000)
        func coverage(storedSentences: Int) -> CoverageMap {
            let pieces = storedSentences > 0 ? whole.plan(hole: 0..<storedSentences).map { stored($0) } : []
            return CoverageMap(chapterIndex: 0, fingerprint: testVoice, sentences: sentences, pieces: pieces)
        }
        func demand(stayed: TimeInterval?, inFlight: [Range<Int>] = [], playback: Int = 0) -> AheadPlanner.Demand {
            AheadPlanner.Demand(playheadSentence: 0, stayedSeconds: stayed, inFlight: inFlight, playbackRequestsInFlight: playback)
        }
        // Nothing stored: audio must start.
        #expect(planner.wantedPriority(coverage: coverage(storedSentences: 0), demand: demand(stayed: 0)) == .interactive)
        // The first piece is there (12 s) and playback has not stayed 3 s: nothing.
        #expect(planner.wantedPriority(coverage: coverage(storedSentences: 3), demand: demand(stayed: 1)) == nil)
        // After that the buffer playback itself needs: the first 5 minutes.
        #expect(planner.wantedPriority(coverage: coverage(storedSentences: 3), demand: demand(stayed: 30)) == .playback)
        #expect(planner.wantedPriority(coverage: coverage(storedSentences: 50), demand: demand(stayed: nil)) == .playback)
        // 5 minutes are stored (75 sentences = 300 s): the rest of the 10 is download class.
        #expect(planner.wantedPriority(coverage: coverage(storedSentences: 80), demand: demand(stayed: nil)) == .download)
        #expect(planner.wantedPriority(coverage: coverage(storedSentences: 80), demand: demand(stayed: 30)) == nil)   // not settled yet
        #expect(planner.wantedPriority(coverage: coverage(storedSentences: 160), demand: demand(stayed: nil)) == nil)
        #expect(planner.wantedPriority(coverage: coverage(storedSentences: 400), demand: demand(stayed: nil)) == nil)
        // A cap on seconds ahead (a lower config standing in) is honored: nothing beyond 2 minutes.
        let lower = PlanningCaps(
            maxPieceCharacters: RetryDefaults.lowerConfigPieceCharacters, maxAheadSeconds: RetryDefaults.lowerConfigAheadSeconds)
        #expect(planner.wantedPriority(coverage: coverage(storedSentences: 20), demand: demand(stayed: nil), caps: lower) == .playback)
        #expect(planner.wantedPriority(coverage: coverage(storedSentences: 40), demand: demand(stayed: nil), caps: lower) == nil)

        // It never disagrees with `next`: a request has that priority, and nil means "enough".
        for storedSentences in stride(from: 0, through: 170, by: 5) {
            for stayed: TimeInterval? in [0, 2, 5, 20, 59, 61, 80, nil] {
                let map = coverage(storedSentences: storedSentences)
                let wanted = planner.wantedPriority(coverage: map, demand: demand(stayed: stayed))
                switch planner.next(coverage: map, demand: demand(stayed: stayed), caps: .none) {
                case .request(_, let priority): #expect(priority == wanted)
                case .wait(.enoughAhead): #expect(wanted == nil)
                case .wait(let reason): Issue.record("unexpected wait \(reason)")
                }
                // Requests in flight stop `next`, not the wish.
                if let wanted, wanted != .download {
                    let busy = demand(stayed: stayed, playback: 5)
                    #expect(planner.wantedPriority(coverage: map, demand: busy) == wanted)
                    #expect(planner.next(coverage: map, demand: busy, caps: .none) == .wait(.inFlightLimit))
                }
            }
        }
    }

    /// The ladder and the ceiling are walked by `CloudGate`, which hands the planner one
    /// size per permit (`TextPermit.planningCaps`). The planner keeps no copy of the rule; it
    /// only never exceeds what it is handed. (Replaces the tests of the planner's own
    /// `PieceSizeLadder`, which repeated the gate's rule.)
    @Test func thePlannerNeverExceedsTheSizeItIsHanded() {
        // 80 → 150 → 300 → … (what lies between 300 and the user's size is not pinned here).
        #expect(RetryDefaults.recoveryLadder.prefix(3) == [80, 150, 300])
        #expect(RetryDefaults.recoveryLadder == RetryDefaults.recoveryLadder.sorted())
        // After losing a 700-character piece the ceiling is 350; after 1,000 it is 500; never under 80.
        #expect(RetryDefaults.sizeCeiling(afterLosing: 700) == 350)
        #expect(RetryDefaults.sizeCeiling(afterLosing: 1000) == 500)
        #expect(RetryDefaults.sizeCeiling(afterLosing: 150) == 80)
        #expect(RetryDefaults.sizeCeiling(afterLosing: 80) == 80)

        #expect(PlanningCaps.none.pieceLimit(700) == 700)
        #expect(PlanningCaps(maxPieceCharacters: 80, lastDeliveredCharacters: 40).pieceLimit(700) == 40)
        #expect(PlanningCaps(maxPieceCharacters: 80, lastDeliveredCharacters: 0).pieceLimit(700) == 1)
        #expect(PlanningCaps(maxPieceCharacters: 80, lastDeliveredCharacters: 500).pieceLimit(700) == 80)

        let sentences = syntheticSentences(Array(repeating: 10, count: 400))
        let coverage = CoverageMap(chapterIndex: 0, fingerprint: testVoice, sentences: sentences, pieces: [])
        for requestSize in [50, 80, 120, 300, 700, 1000] {
            let planner = AheadPlanner(requestSize: requestSize)
            for ceiling in [80, 100, 150, 151, 299, 300, 350, 500, 2000] {
                for step in RetryDefaults.recoveryLadder + [requestSize] {
                    let caps = PlanningCaps(maxPieceCharacters: step, sizeCeiling: ceiling, maxRequestsInFlight: 1)
                    #expect(caps.pieceLimit(requestSize) == min(step, ceiling, requestSize))
                    // Settled playback, nothing stored: whatever is planned fits the cap.
                    for stayed: TimeInterval? in [0, 5, nil] {
                        let demand = AheadPlanner.Demand(playheadSentence: 0, stayedSeconds: stayed)
                        let piece = planner.next(coverage: coverage, demand: demand, caps: caps).piece
                        #expect(piece != nil)
                        #expect((piece?.characterCount ?? 0) <= min(step, ceiling, requestSize))
                    }
                    let job = planner.nextBufferingPiece(coverage: coverage, range: 0..<400, isAudioPlaying: false, caps: caps).piece
                    #expect(job?.characterCount == min(step, ceiling, requestSize) / 10 * 10)
                }
            }
        }
    }

    /// PLAN 6.7: a lower config playing while a higher one is only rate-limited buys at most
    /// about 2 minutes ahead in pieces of at most 300 characters.
    @Test(arguments: [1.0, 1.5, 3.0])
    func theCapOnSecondsAheadIsHonored(speed: Double) {
        let caps = PlanningCaps(
            maxPieceCharacters: RetryDefaults.lowerConfigPieceCharacters, maxAheadSeconds: RetryDefaults.lowerConfigAheadSeconds)
        #expect(caps.maxAheadSeconds == 120)
        #expect(caps.maxPieceCharacters == 300)
        let sentences = novelSentences(count: 4000, seed: 5)
        let planner = AheadPlanner(
            policy: SpeedModel.policy(speed: speed, ahead: 30), requestSize: 700, latency: .seed,
            audio: SpeedModel.audio(speed: speed))
        var simulation = ListeningSimulation(sentences: sentences, planner: planner, audio: SpeedModel.audio(speed: speed))
        simulation.caps = caps
        simulation.seek(to: 0)
        var mostPlanned: TimeInterval = 0
        var time: TimeInterval = 0
        while time < 600 {
            time += 1
            simulation.run(until: time)
            let levels = planner.levels(coverage: simulation.coverage, demand: simulation.demand)
            mostPlanned = max(mostPlanned, levels.plannedAheadSeconds)
        }
        #expect(mostPlanned <= 120)
        #expect(mostPlanned > 100)                         // and the two minutes are used
        #expect(simulation.underruns == 0)
        #expect(simulation.starts.allSatisfy { $0.piece.characterCount <= 300 && $0.priority != .download })
        // Requests stay full-sized: no trickle of single sentences under the cap.
        let steady = simulation.starts.filter { $0.time > 120 }
        let average = steady.reduce(0) { $0 + $1.piece.characterCount } / max(steady.count, 1)
        #expect(average > 240)
    }
}
