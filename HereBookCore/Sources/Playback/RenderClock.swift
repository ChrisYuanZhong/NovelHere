import Foundation

/// How far the time-pitch unit runs ahead of its own output, in samples of its input,
/// measured in the offline engine (docs/spikes/playback-engine.md). The latency properties
/// of both nodes report 0.
struct TimePitchLookAhead: Equatable {
    /// What the unit holds once it is running: the player node had delivered exactly
    /// 1,024 + 768 x rate samples more than the unit had put out, at every rate from 0.5
    /// to 3, when the render quanta were multiples of 512 frames.
    var typical: Int64
    /// The most it holds: with other quanta the figure was up to 511 higher (the unit
    /// pulls in blocks of 512). A sample this far behind the player has begun to come out.
    var most: Int64
    /// How far behind the player a sample is when nothing of it is still to come out. At
    /// exactly 1x the unit is a delay, so this is `most`. At every other rate it spreads a
    /// sample over the frames around it: the last non-zero frame of an item came out with
    /// the player up to 3,393 (0.5x), 4,171 (1.05x), 5,056 (1.5x), 6,063 (2x) and 8,121
    /// (3x) samples past the item's end, for quanta of 64 to 2,048 frames. The line lies
    /// 600 to 850 samples above every rate measured.
    var settled: Int64

    init(rate: Double) {
        typical = Int64((1_024 + 768 * rate).rounded())
        most = typical + 511
        settled = rate == 1 ? most : Int64((3_072 + 1_920 * rate).rounded())
    }
}

/// The renderer's positions on one never-ending timeline of canonical samples, whatever
/// the player node's own timeline does (it restarts at 0 on every start):
/// - `pulled`: what the player node has delivered to the time-pitch unit. Stopping the
///   player node and scheduling again from this sample continues without a gap.
/// - `rendered`: the sample the time-pitch unit is putting out, as well as it is known:
///   `pulled` less the unit's typical look-ahead. `position()` and the scheduling read it.
/// - `begun`: every sample before it has begun to come out for certain (`started`,
///   `recovered`).
/// - `settled`: every sample before it has come out whole (`finished`, `failed`).
///
/// All only move forward, and `settled <= begun <= rendered <= pulled`. Used by
/// `EngineAudioRenderer` only; `AudioGraph.startPlayer` is what makes the player's sample
/// time mean the same with the device and the offline output.
struct RenderClock {
    /// Timeline sample of the player's sample time 0.
    private var base: Int64 = 0
    private(set) var pulled: Int64 = 0
    private(set) var rendered: Int64 = 0
    private(set) var begun: Int64 = 0
    private(set) var settled: Int64 = 0

    /// Takes a reading of the player's clock. Nil (player or engine not running) and a
    /// negative time (the start of the player lies ahead) move `pulled` nowhere.
    mutating func read(playerSampleTime: Int64?, lookAhead: TimePitchLookAhead) {
        if let playerSampleTime {
            pulled = max(pulled, base + playerSampleTime)
        }
        rendered = max(rendered, pulled - lookAhead.typical)
        begun = max(begun, pulled - lookAhead.most)
        settled = max(settled, pulled - lookAhead.settled)
    }

    /// The player was stopped and started again: its sample time 0 is where `pulled` stands.
    mutating func playerRestarted() {
        base = pulled
    }

    /// The time-pitch unit was flushed: nothing that was pulled is still to come out.
    mutating func timePitchFlushed() {
        rendered = pulled
        begun = pulled
        settled = pulled
    }
}
