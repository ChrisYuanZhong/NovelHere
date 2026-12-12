import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

// Decision 85 (UPDATE 4, 5): one grow-with-time ramp after Play, every jump and a speed
// change, with the app's streaming (a piece plays from its first byte, the seed 0.9 s after
// it was sent; PLAN 6.7 rule 5). The audio model is the seed's: 0.2 s per character plus
// 0.84 s per request at 1x, both divided by the speed; latency 0.5 s + 10 ms per character.
// The planner is called every 50 ms, as the scheduler is on every demand.

@Suite struct OneRampSimulations {
    static let sentences = novelSentences(count: 2400, seed: 85)

    enum Event: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case play, jump, speedChange
        var testDescription: String { rawValue }
    }

    struct Request: CustomStringConvertible {
        /// Seconds after the event.
        var time: TimeInterval
        var characters: Int
        /// The size the planner asked for (whole sentences up to it).
        var sizeLimit: Int
        var priority: PlanningPriority
        var description: String { "\(String(format: "%.2f", time)) s \(characters)/\(sizeLimit) \(priority)" }
    }

    static func simulation(speed: Double, requestSize: Int) -> ListeningSimulation {
        var simulation = ListeningSimulation(
            sentences: sentences, planner: SpeedModel.planner(speed: speed, requestSize: requestSize),
            audio: SpeedModel.audio(speed: speed))
        simulation.firstByte = SynthesisSeeds.firstByteSeconds
        return simulation
    }

    /// `event` at `speed` (a speed change: to `speed`, from 2x when `speed` is 1x, else from
    /// 1x), and the 90 s after it. Returns the simulation and the requests after the event.
    static func run(_ event: Event, speed: Double, requestSize: Int = 1000) -> (ListeningSimulation, [Request]) {
        let startSpeed = event == .speedChange ? (speed == 1 ? 2 : 1) : speed
        var simulation = simulation(speed: startSpeed, requestSize: requestSize)
        simulation.press(at: 300)
        var at: TimeInterval = 0
        switch event {
        case .play:
            break
        case .jump:
            simulation.run(until: 40)
            at = simulation.now
            simulation.jump(to: 1200)
        case .speedChange:
            simulation.run(until: 40)
            at = simulation.now
            simulation.retune(
                planner: SpeedModel.planner(speed: speed, requestSize: requestSize), audio: SpeedModel.audio(speed: speed))
        }
        let before = simulation.starts.count
        simulation.run(until: at + 90)
        let requests = simulation.starts.dropFirst(before).map {
            Request(time: $0.time - at, characters: $0.piece.characterCount, sizeLimit: $0.piece.sizeLimit, priority: $0.priority)
        }
        return (simulation, requests)
    }

    /// When the second request goes, in seconds after the event, as PLAN 6.2 lists it:
    /// after 3 s heard (audio starts at the first byte, 0.9 s after the first request), or
    /// just in time before that when the first piece or the step is too short to wait
    /// behind (decision 85, UPDATE 4 and 5). Stated per case, not derived from the planner.
    /// - Play and a jump wait at 1x and 2x; at 3x the ramp's second piece goes just in time
    ///   (88 and 69 characters last about 6.2 s and 4.9 s at 3x).
    /// - A speed change waits at 1x; at 2x and 3x the step is the sentence playing (35 and
    ///   45 characters, under the 40 and 60 of 20 × the speed) and the First Request goes
    ///   just in time, about 1.7 s and 1.1 s into it.
    static let secondRequestAt: [Event: [Double: TimeInterval]] = [
        .play: [1: 4.00, 2: 4.00, 3: 2.60],
        .jump: [1: 4.55, 2: 4.55, 3: 1.90],
        .speedChange: [1: 3.95, 2: 2.65, 3: 2.05],
    ]

    /// UPDATE 4: the first four requests after Play, a jump and a speed change at 1x, 2x and
    /// 3x: their sizes and send times, no gap, and no just-in-time first pieces beyond the
    /// ladder's own (the owner on 2x and 3x: "this is not good").
    @Test(arguments: Event.allCases, [1.0, 2.0, 3.0])
    func theFirstFourRequests(event: Event, speed: Double) throws {
        let (simulation, requests) = Self.run(event, speed: speed)
        let four = Array(requests.prefix(4))
        print("decision 85, \(event) at \(speed)x, first four: \(four.map(\.description).joined(separator: ", ")); \(simulation.underruns) underruns, lowest playable ahead \(String(format: "%.2f", simulation.minimumBuffer)) s")
        try #require(four.count == 4)
        #expect(simulation.underruns == 0)
        #expect(simulation.minimumBuffer >= 0.3)
        let secondPiece = min(max(Int((150 * speed).rounded()), 150), 300)
        let secondAt = try #require(Self.secondRequestAt[event]?[speed])
        #expect(abs(four[1].time - secondAt) < 0.051, "second request at \(four[1].time) s, expected \(secondAt) s")
        // The second request is bought ahead: on time, not awaited.
        #expect(four[1].priority == .playback)
        let ladder: Int
        switch event {
        case .play, .jump:
            ladder = 1
            // The first size at once (a jump: after the 0.6 s debounce, or the 1 s spacing).
            #expect(four[0].priority == .interactive)
            #expect(four[0].characters <= FirstRequestSize.defaultCharacters)
            #expect(four[0].time <= (event == .jump ? 1 : 0) + 0.051)
            #expect(four[1].characters <= secondPiece)
        case .speedChange:
            ladder = 2
            // The step at once: 20 characters × the speed, at least the sentence playing.
            #expect(four[0].priority == .interactive)
            #expect(four[0].characters <= max(RetuneDefaults.firstStepCharacters(atSpeed: speed), 45))
            #expect(four[0].time <= 1 + 0.051)
            // Then the First Request (see `secondRequestAt`), then the ramp.
            #expect(four[1].characters <= FirstRequestSize.defaultCharacters)
            #expect(four[2].characters <= secondPiece)
        }
        // No extra just-in-time pieces: after the ladder every request is bought ahead, at
        // the ramp's sizes (150 and up), never another first-size piece.
        #expect(requests.dropFirst(ladder).allSatisfy { $0.priority != .interactive })
        #expect(requests.dropFirst(ladder).allSatisfy { $0.sizeLimit >= SeekBuyingDefaults.secondPieceCharacters.lowerBound })
        #expect(requests.allSatisfy { $0.characters <= 1000 })
    }

    /// UPDATE 4: Play, listen 10 s, stop. What it bought, by speed: the first size, the
    /// second piece after 3 s heard, and the ramp's pieces of at most half of 4 × the time
    /// heard. A first byte of 0.9 s: about 9 s heard at 10 s.
    @Test(arguments: [1.0, 2.0, 3.0])
    func playThenStopAfterTenSeconds(speed: Double) {
        var simulation = Self.simulation(speed: speed, requestSize: 1000)
        simulation.press(at: 300)
        simulation.run(until: 10)
        let sizes = simulation.starts.map(\.piece.characterCount)
        print("decision 85, Play then stop after 10 s at \(speed)x: \(simulation.countedCharacters) counted in \(sizes) characters")
        #expect(simulation.underruns == 0)
        #expect(sizes.first.map { $0 <= FirstRequestSize.defaultCharacters } == true)
        // Bought ahead at most 1.5 × the target at 9 s heard (36 s) and the first piece;
        // what that holds grows with the speed (0.2 / speed s per character).
        let heard = simulation.stayed
        let bound = Int(((1.5 * 4 * heard + 0.84) * speed / 0.2).rounded(.up)) + FirstRequestSize.defaultCharacters + 300
        #expect(sizes.reduce(0, +) <= bound, "\(sizes.reduce(0, +)) > \(bound)")
        #expect(simulation.starts.dropFirst().allSatisfy { $0.priority == .playback })
    }
}
