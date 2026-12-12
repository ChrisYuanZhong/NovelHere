import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

// PLAN 12 "Deterministic simulations" for the planning rules of PLAN 6.2: what seeking costs,
// and whether the staged ramp keeps audio queued. Clock, provider latency and audio length are
// scripted (`ListeningSimulation`); the seeds are the figures measured in
// docs/spikes/azure-measurements.md: 0.5 s + 0.010 s per character, 0.200 s of audio per
// character plus 0.84 s per request. Counting: 2 per character plus 40 per request.
//
// Speed is a synthesis setting (design-2 §1.7): the voice makes the audio at the speed, so a
// simulation at speed s plans with the pace at the speed (0.2 / s seconds per character), and
// its scripted provider returns audio of that length, played at 1x.
// The first piece is the first request size (100 characters), not 12 s of listening
// (design-2 §2.3), so an abandoned seek costs the same at every speed.

/// A policy and an audio model for audio made at `speed` (design-2 §1.7).
enum SpeedModel {
    static func policy(speed: Double, ahead: Int = 10, behind: BufferSettings.Behind = .audioMinutes(15)) -> BufferPolicy {
        BufferPolicy(
            settings: BufferSettings(aheadMinutes: ahead, behind: behind), synthesisSpeed: speed, secondsPerCharacter: 0.2 / speed)
    }

    static func audio(speed: Double) -> AudioLengthModel {
        AudioLengthModel(perCharacter: 0.2 / speed, perRequest: 0.84 / speed)
    }

    static func planner(speed: Double, requestSize: Int, latency: LatencyModel = .seed, behind: BufferSettings.Behind = .audioMinutes(15)) -> AheadPlanner {
        AheadPlanner(policy: policy(speed: speed, behind: behind), requestSize: requestSize, latency: latency, audio: audio(speed: speed))
    }
}

@Suite struct SeekCostSimulations {
    static let sentences = novelSentences(count: 3200, seed: 2026)

    private func simulation(
        speed: Double = 1, requestSize: Int = 700, behind: BufferSettings.Behind = .audioMinutes(15),
        sentences: [TTSSentence] = SeekCostSimulations.sentences
    ) -> ListeningSimulation {
        ListeningSimulation(
            sentences: sentences, planner: SpeedModel.planner(speed: speed, requestSize: requestSize, behind: behind),
            audio: SpeedModel.audio(speed: speed))
    }

    /// PLAN 6.2 with design-2 §2.3: an abandoned seek costs its first piece at 3 s (the
    /// first request size, 100 characters: about 240 counted) and about 1,300 at 20 s,
    /// instead of build 0's ~2,900–4,700.
    @Test(arguments: [300, 700, 1000])
    func anAbandonedSeekCostsItsFirstPieceAt3SecondsAndAbout1300At20(requestSize: Int) {
        var simulation = simulation(requestSize: requestSize)
        simulation.seek(to: 1500)
        simulation.run(until: 0.55)
        #expect(simulation.starts.isEmpty)                     // debounce: nothing yet
        simulation.run(until: 3)
        #expect(simulation.starts.count == 1)
        #expect(simulation.starts[0].piece.sentenceRange.lowerBound == 1500)
        #expect(abs(simulation.starts[0].time - 0.6) < 0.051)
        #expect((140...240).contains(simulation.countedCharacters))      // one piece of at most 100 characters

        let atThree = simulation.countedCharacters
        simulation.run(until: 20)
        print("abandoned seek, request size \(requestSize): \(atThree) counted at 3 s, \(simulation.countedCharacters) at 20 s in \(simulation.starts.count) requests \(simulation.starts.map { "\(String(format: "%.1f", $0.time))s:\($0.piece.characterCount)" })")
        #expect((1000...1500).contains(simulation.countedCharacters))
        #expect(simulation.starts.count <= 6)
        #expect(simulation.underruns == 0)
        // Nothing before the seek point is bought: no automatic back-fill.
        #expect(simulation.starts.allSatisfy { $0.piece.sentenceRange.lowerBound >= 1500 })
        // The draft-5 rule bought 2,900–4,700 by now.
        #expect(simulation.countedCharacters < 2900 / 2)

        // Staying longer keeps buying in proportion: 4 × the time stayed ahead, 5 minutes at 75 s.
        for time in stride(from: 21.0, through: 74, by: 1) {
            simulation.run(until: time)
            let planned = simulation.planner.levels(coverage: simulation.coverage, demand: simulation.demand).plannedAheadSeconds
            #expect(planned >= 4 * simulation.stayed - 0.5)
            #expect(planned <= 6 * simulation.stayed + 35)          // within 1.5 × the target and one second piece
        }
        simulation.run(until: 90)
        #expect(simulation.storedAheadSeconds >= 290)
        #expect(simulation.underruns == 0)
    }

    /// The same over 40 seek targets, so that the figure does not hang on one place in the text.
    @Test func theAverageCostOfAnAbandonedSeek() {
        var atThree: [Int] = []
        var atTwenty: [Int] = []
        var requestsAtThree = 0
        for target in stride(from: 40, to: 3000, by: 74) {
            var simulation = simulation()
            simulation.step = 0.1
            simulation.seek(to: target)
            simulation.run(until: 3)
            atThree.append(simulation.countedCharacters)
            requestsAtThree = max(requestsAtThree, simulation.starts.count)
            simulation.run(until: 20)
            atTwenty.append(simulation.countedCharacters)
            #expect(simulation.underruns == 0)
        }
        let meanAtThree = atThree.reduce(0, +) / atThree.count
        let meanAtTwenty = atTwenty.reduce(0, +) / atTwenty.count
        print("abandoned seek over \(atThree.count) targets at 1x: mean \(meanAtThree) at 3 s (max \(atThree.max()!)), mean \(meanAtTwenty) at 20 s (\(atTwenty.min()!)...\(atTwenty.max()!))")
        #expect((180...240).contains(meanAtThree))           // the first request size: 100 characters
        #expect((1000...1400).contains(meanAtTwenty))
        #expect(atTwenty.max()! <= 1500)
        // A first sentence too short to carry 3 s is topped up at once: at most one more
        // first piece, never more.
        #expect(requestsAtThree <= 2)
        #expect(atThree.max()! <= 280)
    }

    /// The same rule at other speeds: the first piece is a number of characters, so the
    /// cost at 3 s is the same at every speed; later the ramp follows the listening time,
    /// which holds more text at a higher speed.
    @Test(arguments: [0.5, 1.0, 1.5, 2.0])
    func theCostOfAnAbandonedSeekAtThreeSecondsDoesNotGrowWithSpeed(speed: Double) {
        var simulation = simulation(speed: speed)
        simulation.seek(to: 1500)
        simulation.run(until: 3)
        #expect(simulation.starts.count == 1)
        #expect(simulation.countedCharacters <= 240)
        let atThree = simulation.countedCharacters
        simulation.run(until: 20)
        print("abandoned seek at \(speed)x: \(atThree) counted at 3 s, \(simulation.countedCharacters) at 20 s in \(simulation.starts.count) requests")
        #expect(Double(simulation.countedCharacters) <= 1500 * max(speed, 1))
        #expect(simulation.underruns == 0)
    }

    /// PLAN 12: "20 seeks 3 s apart ... buy ≤ 4,000 counted characters and never empty the
    /// limiter"; at most 18 request starts in any 60 s (PLAN 6.5). Each jump carries the
    /// start ladder, as in the app (decision 85: the first size, then the one ramp).
    @Test(arguments: [1.0, 2.0, 3.0])
    func twentySeeksThreeSecondsApart(speed: Double) {
        var simulation = simulation(speed: speed)
        for seek in 0..<20 {
            simulation.run(until: Double(seek) * 3)
            simulation.jump(to: 100 + seek * 150)
        }
        simulation.run(until: 60)             // abandoned 3 s after the last seek
        print("20 seeks 3 s apart at \(speed)x: \(simulation.countedCharacters) counted in \(simulation.starts.count) requests, most starts in 60 s: \(simulation.mostStartsPerMinute)")
        if speed == 1 { #expect(simulation.countedCharacters <= 4000) }
        #expect(Double(simulation.countedCharacters) <= 4000 * speed)
        #expect(simulation.mostStartsPerMinute <= 18)
        #expect(simulation.starts.count <= 16)
        // Every request is the first piece of a seek, at that seek's target.
        #expect(simulation.starts.allSatisfy { $0.priority == .interactive && ($0.piece.sentenceRange.lowerBound - 100) % 150 == 0 })
        #expect(Set(simulation.starts.map(\.piece.sentenceRange.lowerBound)).count == simulation.starts.count)

        // The listener stays at the last place: audio comes, and the minute stays within 18 starts.
        simulation.run(until: 150)
        #expect(simulation.mostStartsPerMinute <= 18)
        #expect(simulation.playbackStartedAt != nil)
        #expect(simulation.storedAheadSeconds >= 290)
    }

    /// The reviewers' skimming case: ten stops of 15 s each. The draft-5 rules bought about
    /// 4,700 counted characters per stop.
    @Test func skimmingWithFifteenSecondsOnEachStop() {
        var simulation = simulation()
        for stop in 0..<10 {
            simulation.run(until: Double(stop) * 15)
            simulation.seek(to: 100 + stop * 300)
        }
        simulation.run(until: 150)
        let perStop = simulation.countedCharacters / 10
        print("skimming, 10 stops of 15 s at 1x: \(perStop) counted per stop, \(simulation.starts.count) requests, most starts in 60 s: \(simulation.mostStartsPerMinute)")
        #expect(perStop <= 1100)
        #expect(simulation.mostStartsPerMinute <= 18)
        #expect(simulation.underruns == 0)
    }

    /// PLAN 6.2 / 12: five quick "下一章" presses cause at most one request.
    @Test func fiveQuickNextChapterPressesCauseAtMostOneRequest() {
        var simulation = simulation()
        for press in 0..<5 {
            simulation.run(until: Double(press) * 0.2)
            simulation.seek(to: 400 + press * 400)         // stand-ins for five chapter starts
        }
        simulation.run(until: 2.25)
        #expect(simulation.starts.isEmpty)
        simulation.run(until: 5)
        #expect(simulation.starts.count == 1)
        #expect(simulation.starts[0].piece.sentenceRange.lowerBound == 2000)
        #expect(abs(simulation.starts[0].time - 2.3) < 0.051)      // 1.5 s after the fifth press
        #expect(simulation.countedCharacters <= 240)          // one first piece of the first request size
    }

    /// The same press pattern at any pace up to the debounce never sends more than one request
    /// before the listener settles.
    @Test(arguments: [0.05, 0.3, 0.55])
    func rapidSkippingSendsOneRequest(gap: Double) {
        var simulation = simulation()
        for press in 0..<12 {
            simulation.run(until: Double(press) * gap)
            simulation.seek(to: 100 + press * 200)
        }
        simulation.run(until: 11 * gap + 2.9)
        #expect(simulation.starts.count == 1)
        #expect(simulation.starts[0].piece.sentenceRange.lowerBound == 2300)
    }
}

@Suite struct StagedRampSimulations {
    struct Outcome {
        var minimumBuffer: TimeInterval
        var underruns: Int
        var firstPieceCharacters: Int
        var startDelay: TimeInterval
    }

    /// Cold start at `speed`, listening for 90 s: the whole ramp and the first settled requests.
    static func coldStart(speed: Double, seed: UInt64, requestSize: Int = 700) -> Outcome {
        var simulation = ListeningSimulation(
            sentences: novelSentences(count: 800, seed: seed),
            planner: SpeedModel.planner(speed: speed, requestSize: requestSize), audio: SpeedModel.audio(speed: speed))
        simulation.step = 0.1
        simulation.seek(to: 0)
        simulation.run(until: 90)
        return Outcome(
            minimumBuffer: simulation.minimumBuffer, underruns: simulation.underruns,
            firstPieceCharacters: simulation.starts.first?.piece.characterCount ?? 0,
            startDelay: simulation.playbackStartedAt ?? .infinity)
    }

    /// The buffer never reaches zero during the staged ramp with the seed latency model
    /// (0.5 s + 0.010 s per character; 0.200 s of audio per character + 0.84 s per request).
    /// The lowest stored audio ahead over 24 texts and two request sizes is printed.
    @Test(arguments: [0.5, 1.0, 2.0])
    func theBufferNeverRunsOutDuringTheRamp(speed: Double) {
        var lowest = TimeInterval.infinity
        var slowestStart: TimeInterval = 0
        var smallestFirstPiece = Int.max
        for seed in 1...24 {
            for requestSize in [300, 1000] {
                let outcome = Self.coldStart(speed: speed, seed: UInt64(seed), requestSize: requestSize)
                #expect(outcome.underruns == 0)
                #expect(outcome.minimumBuffer > 0)
                lowest = min(lowest, outcome.minimumBuffer)
                slowestStart = max(slowestStart, outcome.startDelay)
                smallestFirstPiece = min(smallestFirstPiece, outcome.firstPieceCharacters)
            }
        }
        print("staged ramp at \(speed)x: minimum buffer \(String(format: "%.2f", lowest)) s, slowest start \(String(format: "%.2f", slowestStart)) s after the seek, smallest first piece \(smallestFirstPiece) characters")
        #expect(lowest >= 1.5)
        // Audio starts within the debounce plus the latency of a first piece (the first
        // request size, at most one long sentence over it).
        #expect(slowestStart <= 0.6 + LatencyModel.seed.expectedFinish(characters: FirstRequestSize.defaultCharacters + 45) + 0.11)
    }

    /// The same with a link three times slower than measured: the latency fit shrinks the
    /// pieces instead of letting the queue run dry.
    @Test(arguments: [0.5, 1.0, 2.0])
    func aSlowerLinkStillHoldsWhenThePlannerKnowsItsLatency(speed: Double) {
        let slow = LatencyModel(fixed: 1.5, perCharacter: 0.03)
        var lowest = TimeInterval.infinity
        for seed in 1...12 {
            var simulation = ListeningSimulation(
                sentences: novelSentences(count: 800, seed: UInt64(seed)),
                planner: SpeedModel.planner(speed: speed, requestSize: 700, latency: slow),
                latency: slow, audio: SpeedModel.audio(speed: speed))
            simulation.step = 0.1
            simulation.seek(to: 0)
            simulation.run(until: 90)
            #expect(simulation.underruns == 0)
            lowest = min(lowest, simulation.minimumBuffer)
        }
        print("staged ramp at \(speed)x on a 3x slower link: minimum buffer \(String(format: "%.2f", lowest)) s")
        #expect(lowest > 0)
    }

    /// Sentences as long as the splitter allows (150 characters), and the worst opening for
    /// a cold start: a short first sentence followed by a very long one. Whole sentences under
    /// the first request size would leave a first piece of a second or two there, and with
    /// request starts 1 s apart no second request could arrive in time. The first piece
    /// therefore takes the long sentence too when it would otherwise be under half its size.
    @Test(arguments: [0.5, 1.0, 2.0])
    func longSentencesAndAwkwardOpeningsHold(speed: Double) {
        let policy = SpeedModel.policy(speed: speed)
        let planner = SpeedModel.planner(speed: speed, requestSize: 700)
        let audio = SpeedModel.audio(speed: speed)
        var lowest = TimeInterval.infinity
        for seed in 1...12 {
            var simulation = ListeningSimulation(
                sentences: novelSentences(count: 300, seed: UInt64(seed), lengths: 6...150), planner: planner, audio: audio)
            simulation.step = 0.1
            simulation.seek(to: 0)
            simulation.run(until: 90)
            #expect(simulation.underruns == 0)
            lowest = min(lowest, simulation.minimumBuffer)
        }
        var lowestOpening = TimeInterval.infinity
        var smallestFirstPiece = Int.max
        for first in stride(from: 5, through: 150, by: 5) {
            let sentences = syntheticSentences([first, 150] + Array(repeating: 25, count: 200))
            var simulation = ListeningSimulation(sentences: sentences, planner: planner, audio: audio)
            simulation.seek(to: 0)
            simulation.run(until: 30)
            #expect(simulation.underruns == 0)
            lowestOpening = min(lowestOpening, simulation.minimumBuffer)
            let firstPiece = simulation.starts[0].piece.characterCount
            smallestFirstPiece = min(smallestFirstPiece, firstPiece)
            // Either both sentences in one request, or a first piece of at least half its size.
            #expect(firstPiece == first + 150 || 2 * firstPiece >= policy.firstPieceCharacters)
        }
        print("long sentences at \(speed)x: minimum buffer \(String(format: "%.2f", lowest)) s; short-then-long openings: minimum buffer \(String(format: "%.2f", lowestOpening)) s, smallest first piece \(smallestFirstPiece) characters")
        #expect(lowest > 1)
        // At 2x a first piece of half the first request size is only 5 s of listening, and
        // this simulation plays a response only once all of it is there (the app plays it
        // while it arrives): the margin is thinner, and still never an underrun.
        #expect(lowestOpening > (speed >= 2 ? 0.5 : 1))
    }
}
