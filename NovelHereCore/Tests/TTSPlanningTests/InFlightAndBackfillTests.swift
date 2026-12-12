import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

// PLAN 6.7 rule 5: "A range that is in flight counts as covered for every planner (playback,
// far-ahead, buffering jobs)". PLAN 6.2: back-fill on demand. PLAN 6.5 / 9: buffering jobs.

@Suite struct InFlightCoverageTests {
    private func map(_ sentences: [TTSSentence], _ pieces: [StoredPiece] = []) -> CoverageMap {
        CoverageMap(chapterIndex: 0, fingerprint: testVoice, sentences: sentences, pieces: pieces)
    }

    @Test func aRangeInFlightIsNotAHole() {
        // index 5 is skipped.
        let sentences = syntheticSentences(Array(repeating: 10, count: 12), skipped: [5])
        let empty = map(sentences)
        #expect(empty.holes(in: 0..<12, inFlight: []) == empty.holes(in: 0..<12))
        #expect(empty.holes(in: 0..<12, inFlight: [3..<7]) == [0..<3, 7..<12])
        #expect(empty.holes(in: 0..<12, inFlight: [4..<5]) == [0..<4, 6..<12])
        #expect(empty.holes(in: 0..<12, inFlight: [0..<12]) == [])
        #expect(empty.holes(in: 0..<12, inFlight: [0..<2, 2..<4, 10..<12]) == [4..<10])
        #expect(empty.holes(in: 2..<9, inFlight: [-5..<3, 8..<99]) == [3..<8])
        #expect(empty.needsRequest(3))
        #expect(!empty.needsRequest(3, inFlight: [3..<7]))
        #expect(!empty.needsRequest(5))                 // skipped: needs no audio
        #expect(!empty.needsRequest(99))

        // Stored and in flight together.
        let planner = PiecePlanner(sentences: sentences)
        let partly = map(sentences, planner.plan(hole: 0..<2).map { stored($0) })
        #expect(partly.holes(in: 0..<12, inFlight: [6..<8]) == [2..<5, 8..<12])
        #expect(!partly.needsRequest(1))
        #expect(partly.needsRequest(2, inFlight: [6..<8]))
    }

    @Test func theFirstHoleIsFoundWithoutWalkingTheChapter() {
        let sentences = syntheticSentences(Array(repeating: 10, count: 40), skipped: [0, 5])
        let planner = PiecePlanner(sentences: sentences)
        let coverage = map(sentences, planner.plan(hole: 8..<10).map { stored($0) })
        #expect(coverage.firstHole(in: 0..<40) == 1..<8)
        #expect(coverage.firstHole(in: 0..<40, inFlight: [1..<8]) == 10..<40)
        #expect(coverage.firstHole(in: 0..<40, inFlight: [1..<8, 10..<40]) == nil)
        #expect(coverage.firstHole(in: 8..<10) == nil)
        // Cut off after the sentence that goes over the size: enough to plan one piece.
        #expect(coverage.firstHole(in: 10..<40, maxCharacters: 30) == 10..<14)
        #expect(coverage.firstHole(in: 10..<40, maxCharacters: 0) == 10..<11)
        // Agrees with `holes` everywhere.
        var rng = SplitMix64(seed: 3)
        for _ in 0..<200 {
            let lower = Int.random(in: 0..<40, using: &rng)
            let range = lower..<Int.random(in: lower...40, using: &rng)
            let a = Int.random(in: 0..<40, using: &rng)
            let flights = [a..<min(a + Int.random(in: 0...6, using: &rng), 40)]
            #expect(coverage.firstHole(in: range, inFlight: flights) == coverage.holes(in: range, inFlight: flights).first)
        }
    }

    /// The next playback piece starts after what is in flight, whoever sent it.
    @Test func thePlaybackPlannerSkipsRangesInFlight() {
        let sentences = syntheticSentences(Array(repeating: 20, count: 300))
        let planner = AheadPlanner(policy: BufferPolicy(secondsPerCharacter: 0.2), requestSize: 300)
        let coverage = map(sentences)
        // A buffering job is already fetching 15..<30; playback needs 0 onward.
        let first = planner.next(coverage: coverage, demand: .init(playheadSentence: 0, inFlight: [15..<30]), caps: .none).piece
        #expect(first?.sentenceRange == 0..<5)          // the first request size, 100 characters
        // The settled planner fills up to the job's range and not into it.
        let partly = map(sentences, PiecePlanner(sentences: sentences).plan(hole: 0..<10).map { stored($0) })
        let second = planner.next(coverage: partly, demand: .init(playheadSentence: 0, inFlight: [15..<30]), caps: .none).piece
        #expect(second?.sentenceRange == 10..<15)
        // With that in flight too the next hole is beyond the job's range.
        let third = planner.next(
            coverage: partly, demand: .init(playheadSentence: 0, inFlight: [15..<30, 10..<15], playbackRequestsInFlight: 1), caps: .none).piece
        #expect(third?.sentenceRange == 30..<45)
    }

    /// Playback, far-ahead and a buffering job plan against one in-flight list, in random
    /// order, while requests complete at random: no sentence is ever requested twice.
    @Test(arguments: [1, 2, 3, 4, 5, 6] as [UInt64])
    func noHoleIsPlannedTwice(seed: UInt64) {
        var rng = SplitMix64(seed: seed)
        let sentences = novelSentences(count: 500, seed: seed &+ 100)
        let policy = BufferPolicy(
            settings: BufferSettings(aheadMinutes: 10, behind: .keepAll), synthesisSpeed: 1.5, secondsPerCharacter: 0.2 / 1.5)
        let planner = AheadPlanner(policy: policy, requestSize: [150, 300, 700][Int(seed) % 3])
        var pieces: [StoredPiece] = []
        var coverage = map(sentences)
        var flights: [PlannedPiece] = []
        var requested: [Int: Int] = [:]          // sentence -> times requested
        var playhead = Int.random(in: 100..<200, using: &rng)
        let seekPoint = playhead
        let job = 250..<500

        func send(_ decision: AheadPlanner.Decision, _ flights: inout [PlannedPiece], _ requested: inout [Int: Int]) {
            guard let piece = decision.piece else { return }
            // Never into stored or in-flight text.
            for index in piece.sentenceRange where !sentences[index].isSkipped {
                #expect(!coverage.isCovered(index))
                #expect(!flights.contains { $0.sentenceRange.contains(index) })
                requested[index, default: 0] += 1
            }
            flights.append(piece)
        }

        for _ in 0..<600 {
            let ranges = flights.map(\.sentenceRange)
            switch Int.random(in: 0..<10, using: &rng) {
            case 0...2:     // playback and far-ahead (limits lifted: only the hole rule is tested)
                let stayed: TimeInterval? = Bool.random(using: &rng) ? nil : Double.random(in: 0...90, using: &rng)
                send(planner.next(coverage: coverage, demand: .init(playheadSentence: playhead, stayedSeconds: stayed, inFlight: ranges, isAudioPlaying: false), caps: .none), &flights, &requested)
            case 3...4:     // buffering job
                send(planner.nextBufferingPiece(coverage: coverage, range: job, inFlight: ranges, isAudioPlaying: false, caps: .none), &flights, &requested)
            case 5:         // back-fill
                send(planner.backfill(coverage: coverage, before: seekPoint, previousSentencePressed: Bool.random(using: &rng), stayedSeconds: 10, inFlight: ranges, caps: .none), &flights, &requested)
            case 6...8:     // a response arrives
                guard !flights.isEmpty else { continue }
                let piece = flights.remove(at: Int.random(in: 0..<flights.count, using: &rng))
                pieces.append(stored(piece))
                coverage = map(sentences, pieces)
            default:        // playback moves on through stored audio
                while playhead < sentences.count - 1, coverage.isCovered(playhead), Int.random(in: 0..<4, using: &rng) > 0 { playhead += 1 }
            }
        }
        #expect(requested.values.allSatisfy { $0 == 1 })
        #expect(!requested.isEmpty)

        // Let everything land and let the job finish: its range is bought exactly once.
        pieces += flights.map { stored($0) }
        flights = []
        coverage = map(sentences, pieces)
        while case .request(let piece, _) = planner.nextBufferingPiece(coverage: coverage, range: job, isAudioPlaying: false, caps: .none) {
            for index in piece.sentenceRange where !sentences[index].isSkipped { requested[index, default: 0] += 1 }
            pieces.append(stored(piece))
            coverage = map(sentences, pieces)
        }
        #expect(coverage.holes(in: job) == [])
        #expect(job.allSatisfy { requested[$0] == 1 })
        #expect(requested.values.allSatisfy { $0 == 1 })
        #expect(pieces.flatMap(\.sentences).count == Set(pieces.flatMap(\.sentences)).count)
    }
}

@Suite struct BufferingJobPlanningTests {
    static let sentences = syntheticSentences(Array(repeating: 20, count: 200))

    private let planner = AheadPlanner(policy: BufferPolicy(secondsPerCharacter: 0.2), requestSize: 300)

    private func coverage(storing ranges: [Range<Int>] = []) -> CoverageMap {
        let whole = PiecePlanner(sentences: Self.sentences, requestSize: 1000)
        return CoverageMap(
            chapterIndex: 0, fingerprint: testVoice, sentences: Self.sentences,
            pieces: ranges.flatMap { whole.plan(hole: $0) }.map { stored($0) })
    }

    /// PLAN 9: only holes, nearest first, at the user's request size.
    @Test func aJobFetchesTheNearestHoleAtTheRequestSize() {
        let map = coverage(storing: [0..<10, 30..<40])
        let first = planner.nextBufferingPiece(coverage: map, range: 0..<200, isAudioPlaying: false, caps: .none)
        #expect(first == .request(PiecePlanner(sentences: Self.sentences, requestSize: 300).plan(hole: 10..<25)[0], .download))
        #expect(first.piece?.characterCount == 300)
        // The hole before stored audio is filled up to it, not into it.
        let second = planner.nextBufferingPiece(coverage: map, range: 0..<200, inFlight: [10..<25], downloadRequestsInFlight: 1, isAudioPlaying: false, caps: .none)
        #expect(second.piece?.sentenceRange == 25..<30)
        // Only inside the job's range.
        #expect(planner.nextBufferingPiece(coverage: map, range: 100..<104, isAudioPlaying: false, caps: .none).piece?.sentenceRange == 100..<104)
        #expect(planner.nextBufferingPiece(coverage: map, range: 30..<40, isAudioPlaying: false, caps: .none) == .wait(.rangeCovered(plannedAheadSeconds: 0)))
        #expect(planner.nextBufferingPiece(coverage: map, range: 10..<25, inFlight: [10..<25], isAudioPlaying: false, caps: .none) == .wait(.rangeCovered(plannedAheadSeconds: 0)))
    }

    /// PLAN 6.5 / 6.7: at most 2 requests in flight, 1 while audio is playing.
    @Test func aJobHasTwoRequestsInFlightAndOneWhilePlaying() {
        let map = coverage()
        func next(inFlight: Int, playing: Bool, caps: PlanningCaps = .none, other: Int = 0) -> AheadPlanner.Decision {
            planner.nextBufferingPiece(
                coverage: map, range: 0..<200, inFlight: (0..<inFlight).map { $0 * 15..<($0 + 1) * 15 },
                downloadRequestsInFlight: inFlight, otherRequestsInFlight: other, isAudioPlaying: playing, caps: caps)
        }
        #expect(next(inFlight: 0, playing: false).piece?.sentenceRange == 0..<15)
        #expect(next(inFlight: 1, playing: false).piece?.sentenceRange == 15..<30)
        #expect(next(inFlight: 2, playing: false) == .wait(.inFlightLimit))
        #expect(next(inFlight: 0, playing: true).piece != nil)
        #expect(next(inFlight: 1, playing: true) == .wait(.inFlightLimit))
        // Careful or strict mode, not healthy, no Wi-Fi: nothing.
        #expect(next(inFlight: 0, playing: false, caps: PlanningCaps(allowsDownloads: false)) == .wait(.downloadsPaused))
        // The caller's cap counts every request in flight.
        let one = PlanningCaps(maxRequestsInFlight: 1)
        #expect(next(inFlight: 0, playing: false, caps: one).piece != nil)
        #expect(next(inFlight: 1, playing: false, caps: one) == .wait(.inFlightLimit))
        #expect(next(inFlight: 0, playing: false, caps: one, other: 1) == .wait(.inFlightLimit))
    }

    /// PLAN 6.7 "Buffering jobs": after a loss a job restarts with one small piece, then the
    /// ladder under the ceiling. The sizes come from the caller's caps.
    @Test func aJobRestartsSmallAndStaysUnderTheCeiling() {
        let map = coverage()
        var sizes: [Int] = []
        var flights: [Range<Int>] = []
        let ceiling = RetryDefaults.sizeCeiling(afterLosing: 300)       // 150
        let ladder = RetryDefaults.recoveryLadder
        for step in 0..<5 {
            // What the gate hands out on consecutive clean successes: 80, 150, then the ceiling.
            let caps = PlanningCaps(
                maxPieceCharacters: min(ladder[min(step, ladder.count - 1)], ceiling),
                sizeCeiling: ceiling, maxRequestsInFlight: 1)
            guard let piece = planner.nextBufferingPiece(coverage: map, range: 0..<200, inFlight: flights, isAudioPlaying: false, caps: caps).piece else {
                Issue.record("no piece at step \(step)")
                return
            }
            sizes.append(piece.characterCount)
            flights = [0..<piece.sentenceRange.upperBound]       // as if stored
        }
        #expect(sizes == [80, 140, 140, 140, 140])               // 80, then 150 (seven sentences): the ceiling
    }
}

@Suite struct BackfillTests {
    static let sentences = syntheticSentences(Array(repeating: 20, count: 100))

    private func planner(_ behind: BufferSettings.Behind = .audioMinutes(15), speed: Double = 1) -> AheadPlanner {
        AheadPlanner(
            policy: BufferPolicy(settings: BufferSettings(behind: behind), synthesisSpeed: speed, secondsPerCharacter: 0.2 / speed),
            requestSize: 700)
    }

    private func coverage(storing ranges: [Range<Int>] = [], sentences: [TTSSentence] = BackfillTests.sentences) -> CoverageMap {
        let whole = PiecePlanner(sentences: sentences, requestSize: 1000)
        return CoverageMap(
            chapterIndex: 0, fingerprint: testVoice, sentences: sentences,
            pieces: ranges.flatMap { whole.plan(hole: $0) }.map { stored($0) })
    }

    /// The draft-5 rule ("60 s after every seek the sentences before it are bought") is gone.
    @Test func nothingBeforeASeekPointIsBoughtUnlessAskedFor() {
        let map = coverage(storing: [50..<70])
        for behind in [BufferSettings.Behind.audioMinutes(0), .audioMinutes(5), .audioMinutes(15), .audioMinutes(30)] {
            for stayed: TimeInterval? in [0, 3, 59, 60, 61, 600, nil] {
                #expect(planner(behind).backfill(coverage: map, before: 50, previousSentencePressed: false, stayedSeconds: stayed, caps: .none) == .wait(.notWanted))
            }
            // Playback planning never looks behind the playhead either.
            for stayed: TimeInterval? in [0, 3, 60, 61, 600, nil] {
                let piece = planner(behind).next(coverage: map, demand: .init(playheadSentence: 50, stayedSeconds: stayed), caps: .none).piece
                #expect((piece?.sentenceRange.lowerBound ?? 70) >= 70)
            }
        }
        #expect(!BufferSettings.Behind.audioMinutes(30).backfillsUpFront)
        #expect(BufferSettings.Behind.chapter.backfillsUpFront)
        #expect(BufferSettings.Behind.keepAll.backfillsUpFront)
    }

    @Test func pressingPreviousSentenceBuysTheSentencesBeforeTheSeekPoint() {
        let map = coverage(storing: [50..<70])
        // At once, whatever the stay: a first piece (the first request size, 100 characters),
        // ending at the seek point.
        for stayed: TimeInterval? in [0, 1, 100, nil] {
            let decision = planner().backfill(coverage: map, before: 50, previousSentencePressed: true, stayedSeconds: stayed, caps: .none)
            guard case .request(let piece, let priority) = decision else {
                Issue.record("expected a back-fill request")
                continue
            }
            #expect(priority == .interactive)
            #expect(piece.sentenceRange == 45..<50)
            #expect(piece.characterCount == 100)
            #expect(countedCharacters(piece) == 240)
        }
        // The same at 2x: a number of characters, not of seconds.
        #expect(planner(speed: 2).backfill(coverage: map, before: 50, previousSentencePressed: true, caps: .none).piece?.sentenceRange == 45..<50)
        // Once it is stored or in flight there is nothing more to ask for at this point ...
        #expect(planner().backfill(coverage: map, before: 50, previousSentencePressed: true, inFlight: [45..<50], caps: .none) == .wait(.rangeCovered(plannedAheadSeconds: 0)))
        let filled = coverage(storing: [45..<70])
        #expect(planner().backfill(coverage: filled, before: 50, previousSentencePressed: true, caps: .none) == .wait(.rangeCovered(plannedAheadSeconds: 0)))
        // ... and going further back asks from the new frontier.
        #expect(planner().backfill(coverage: filled, before: 45, previousSentencePressed: true, caps: .none).piece?.sentenceRange == 40..<45)
    }

    @Test func aBackfillStopsAtStoredAudioInFlightRangesAndTheChapterStart() {
        #expect(planner().backfill(coverage: coverage(storing: [48..<49, 50..<70]), before: 50, previousSentencePressed: true, caps: .none).piece?.sentenceRange == 49..<50)
        #expect(planner().backfill(coverage: coverage(storing: [50..<70]), before: 50, previousSentencePressed: true, inFlight: [40..<48], caps: .none).piece?.sentenceRange == 48..<50)
        #expect(planner().backfill(coverage: coverage(), before: 2, previousSentencePressed: true, caps: .none).piece?.sentenceRange == 0..<2)
        #expect(planner().backfill(coverage: coverage(), before: 0, previousSentencePressed: true, caps: .none) == .wait(.rangeCovered(plannedAheadSeconds: 0)))
        #expect(planner().backfill(coverage: coverage(), before: 500, previousSentencePressed: true, caps: .none).piece?.sentenceRange == 95..<100)

        // A long sentence is still sent whole; skipped sentences ride along.
        let odd = syntheticSentences([20, 140, 30, 20, 20], skipped: [3])
        #expect(planner().backfill(coverage: coverage(sentences: odd), before: 2, previousSentencePressed: true, caps: .none).piece?.sentenceRange == 1..<2)
        let piece = planner().backfill(coverage: coverage(sentences: odd), before: 5, previousSentencePressed: true, caps: .none).piece
        #expect(piece?.sentenceRange == 2..<5)
        #expect(piece?.characterCount == 50)
        #expect(piece?.sentences.count == 2)

        // The caller's caps apply.
        let capped = planner().backfill(
            coverage: coverage(), before: 50, previousSentencePressed: true, caps: PlanningCaps(maxPieceCharacters: 30))
        #expect(capped.piece?.sentenceRange == 49..<50)
    }

    /// "or up front when the behind setting is 本章 / 全部保留".
    @Test(arguments: [BufferSettings.Behind.chapter, .keepAll])
    func withAChapterOrKeepAllSettingTheBackfillComesWithoutAPress(behind: BufferSettings.Behind) {
        let map = coverage(storing: [50..<70])
        let planner = planner(behind)
        // Not in the first 3 s at the new place: a seek abandoned at once costs one piece.
        for stayed in [0.0, 1, 2.9] {
            #expect(planner.backfill(coverage: map, before: 50, previousSentencePressed: false, stayedSeconds: stayed, caps: .none) == .wait(.enoughAhead))
        }
        for stayed: TimeInterval? in [3, 10, 600, nil] {
            let decision = planner.backfill(coverage: map, before: 50, previousSentencePressed: false, stayedSeconds: stayed, caps: .none)
            guard case .request(let piece, let priority) = decision else {
                Issue.record("expected an up-front back-fill")
                continue
            }
            #expect(priority == .download)
            #expect(piece.sentenceRange == 45..<50)
        }
        // It is a download: paused with the others.
        #expect(planner.backfill(
            coverage: map, before: 50, previousSentencePressed: false, stayedSeconds: 10,
            caps: PlanningCaps(allowsDownloads: false)) == .wait(.downloadsPaused))
        // A press still gets it at once, and at interactive priority.
        let pressed = planner.backfill(
            coverage: map, before: 50, previousSentencePressed: true, stayedSeconds: 0, caps: PlanningCaps(allowsDownloads: false))
        #expect(pressed == .request(PiecePlanner(sentences: Self.sentences, requestSize: 700).plan(hole: 45..<50, mode: .capped(maxCharacters: 100))[0], .interactive))
    }
}
