import Foundation

/// Whether the output still renders while the renderer plays (PLAN 6.9): the render clock
/// (`RenderClock.rendered`) moves whenever the engine renders, with audio or without (the
/// player node runs while playing, also with nothing to play). An output that goes away is
/// normally reported: the engine posts a configuration change, the session reports an
/// interruption or a media-services reset, and the graph is rebuilt or paused (which stops
/// the watch) within moments. This is for the one that is not, whatever the engine says.
/// Seen in the iOS 27 simulator when the Mac's output device changed under a playing app
/// (AirPods connecting): the simulator's audio I/O failed to start again
/// (`kAudioQueueErr_CannotStartYet`), the engine went on saying it was running and posted
/// nothing, the clock stood still, and with it every event, so the coordinator waited for
/// the end of a sentence for as long as the app ran. An output unit stopped behind the
/// engine's back in the iOS simulator has the engine pause itself instead ("iounit stopped
/// unexpectedly"), again with nothing posted.
///
/// What the renderer does on a loss (a new graph, and after a second loss in a row an
/// error) is proved to bring back an output unit stopped behind the engine's back. Whether
/// a new graph brings back the simulator's output after the Mac's output device changed is
/// not known (PLAN 7): that log suggests the process's audio I/O stays stuck until a
/// relaunch, and then the watch turns the endless silence into an error within seconds.
///
/// Fed by `EngineAudioRenderer` on its timed passes while it plays, with the time of a clock
/// that stands still while the device sleeps (`ProcessInfo.systemUptime`).
struct OutputWatch {
    enum Reading: Equatable {
        /// The clock moved since the last look: the output renders.
        case moving
        /// It has not moved, for less than `limit` so far.
        case still
        /// It has not moved for `limit`: the output is lost.
        case lost
    }

    /// How long the clock may stand still while playing before the output counts as lost.
    let limit: TimeInterval
    private var lastRendered: Int64?
    private var stillSince: TimeInterval = 0

    init(limit: TimeInterval) {
        self.limit = limit
    }

    /// Playing begins (or begins again on a new graph): `rendered` is where the clock stands
    /// at `now`, and the limit runs from here.
    mutating func start(rendered: Int64, at now: TimeInterval) {
        lastRendered = rendered
        stillSince = now
    }

    /// Not playing: nothing is expected to render, nothing is watched.
    mutating func stop() {
        lastRendered = nil
    }

    var isWatching: Bool { lastRendered != nil }

    /// One look while playing: the clock reads `rendered` at `now`. Whether the engine says
    /// it runs does not matter: one the system stopped and reported (an interruption, a
    /// route change) has the renderer paused or rebuilt long before the limit, and one that
    /// stopped itself with nothing reported is as lost as one that still says it runs. Not
    /// watching (never started, or stopped): `.still`, which counts as neither rendering
    /// nor a loss.
    mutating func look(rendered: Int64, at now: TimeInterval) -> Reading {
        guard let last = lastRendered else { return .still }
        if rendered != last {
            lastRendered = rendered
            stillSince = now
            return .moving
        }
        return now - stillSince >= limit ? .lost : .still
    }
}
