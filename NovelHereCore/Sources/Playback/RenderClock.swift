import Foundation

/// The renderer's position on one never-ending timeline of canonical samples, whatever the
/// player node's own timeline does (it restarts at 0 on every start): `rendered`, the
/// sample the player node has delivered to the mixer, which puts it out at once. Every
/// sample before it has been rendered whole; stopping the player node and scheduling again
/// from it continues without a gap. `position()`, the events and the scheduling read it.
///
/// It only moves forward. Used by `EngineAudioRenderer` only; `AudioGraph.startPlayer` is
/// what makes the player's sample time mean the same with the device and the offline
/// output.
struct RenderClock {
    /// Timeline sample of the player's sample time 0.
    private var base: Int64 = 0
    private(set) var rendered: Int64 = 0

    /// Takes a reading of the player's clock. Nil (player or engine not running) and a
    /// negative time (the start of the player lies ahead) move nothing.
    mutating func read(playerSampleTime: Int64?) {
        if let playerSampleTime {
            rendered = max(rendered, base + playerSampleTime)
        }
    }

    /// The player was stopped and started again: its sample time 0 is where `rendered`
    /// stands.
    mutating func playerRestarted() {
        base = rendered
    }
}
