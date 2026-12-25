import Foundation

public struct RenderItemID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UUID

    public init(rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue.uuidString }
}

/// One thing to play: a source of canonical PCM and how to play it. The coordinator keeps
/// the map from item id to what the item is (which stored piece, which local sentence).
public struct RenderItem: Sendable {
    public let id: RenderItemID
    /// Already positioned at the sample playback enters at.
    public let source: any PCMSource
    /// Stop before this sample of the item's timeline; nil plays to the end of the source.
    public var endSample: Int?
    /// Samples over which the gain rises from 0 at the start of the item: a short fade-in
    /// when audio is entered in the middle of a piece (PLAN 6.4 rule 3). 0 for none.
    public var fadeInSamples: Int
    /// Linear gain, 1 = unchanged, fixed for the item. The on-device voice is gain-matched
    /// to the cloud voice with it (PLAN 6.7 hand-off; `SpeechLevelMeter.gain`).
    public var gain: Float

    public init(
        id: RenderItemID = RenderItemID(), source: any PCMSource, endSample: Int? = nil,
        fadeInSamples: Int = 0, gain: Float = 1
    ) {
        self.id = id
        self.source = source
        self.endSample = endSample
        self.fadeInSamples = fadeInSamples
        self.gain = gain
    }
}

/// Where playback is: an item and a sample on that item's timeline (the timeline of
/// `PCMChunk.startSample`; the renderer plays at 1x). The coordinator turns it into a
/// sentence with the piece's stored offsets.
///
/// It is the sample the engine is rendering, within `RendererLimits.positionToleranceSeconds`.
/// What is heard lags the render by the output latency of the route (more on Bluetooth),
/// which is not part of this value.
public struct RenderPosition: Sendable, Hashable {
    public var item: RenderItemID
    public var sample: Int

    public init(item: RenderItemID, sample: Int) {
        self.item = item
        self.sample = sample
    }

    /// Seconds from the start of the item.
    public var seconds: TimeInterval { CanonicalAudio.seconds(forSamples: sample) }
}

/// The numbers the renderer and its caller agree on.
public enum RendererLimits {
    /// Decoded audio kept ahead of playback, per PLAN 6.9.
    public static let decodeWindowSeconds: TimeInterval = 30
    /// The most audio the player node holds beyond what is rendered, in seconds.
    /// Everything further ahead is PCM the renderer still holds itself, so `truncate`,
    /// `stop`, an end sample and the output gain act exactly on it; inside the horizon they
    /// may take effect late by up to this much.
    public static let scheduledHorizonSeconds: TimeInterval = 1.0
    /// How far `position()` may be from the sample being rendered.
    public static let positionToleranceSeconds: TimeInterval = 0.1
    /// Silence the output renders for want of samples before `stalled` is sent. An item
    /// whose first chunk is a task switch away is not a stall.
    public static let stallGraceSeconds: TimeInterval = 0.25
}

public enum RendererError: Error, Equatable, Sendable {
    /// The audio graph could not be built (`OSStatus` or the error's code): the output has
    /// no usable format (no route), or the engine refused its set-up. Thrown by `prepare`
    /// and by every call that prepares first. Nothing plays; the next call tries again.
    case graphUnavailable(code: Int)
    /// The graph exists, and the engine or the player could not be started (`OSStatus` or
    /// the error's code). Nothing plays; the renderer stays paused.
    case engineStartFailed(code: Int)
}

/// What the renderer reports. Every event is defined on the render timeline: "rendered"
/// means the engine pulled the sample for output. On a device it is heard one output
/// latency later; in offline (manual rendering) tests it is the only thing there is.
///
/// Events come late, never early: they are sent when the renderer next looks at its clock
/// after the sample was rendered (offline after every render quantum, on a device on its
/// timer). At a join the earlier item's `finished` comes first and the next item's
/// `started` follows it, and `position()` is in the next item as soon as its first sample
/// is rendered.
public enum RendererEvent: Sendable, Equatable {
    /// The first sample of the item was rendered.
    case started(RenderItemID)
    /// Playing, the item is the one to be rendered next, and the output has had nothing to
    /// render for `RendererLimits.stallGraceSeconds` because the item's source has not
    /// delivered (an underrun: the response arrives more slowly than it plays, or has not
    /// brought its first audio yet). May be the first event of an item.
    case stalled(RenderItemID)
    /// Audio of an item that stalled after it had started is rendered again. An item that
    /// stalled before its first sample gets `started` instead.
    case recovered(RenderItemID)
    /// The item's last sample (or the sample before its end sample) was rendered. The next
    /// queued item, if any, follows without a gap. Sent alone, without `started`, for an
    /// item that ends without a sample to play (an empty source, an end at or before its
    /// first sample).
    case finished(RenderItemID)
    /// The item's source threw. What it had delivered is played out, then this is sent and
    /// the queue behind it plays on. Sent at once when nothing of the item is left to play.
    case failed(RenderItemID)
    /// The audio graph was rebuilt: by the renderer itself on an engine configuration
    /// change (a route with another hardware format) or after `outputLost`, or by
    /// `rebuild()`. Everything queued is gone and the renderer is paused. `lastPosition` is
    /// what `position()` returned just before. The coordinator answers with `stop()`,
    /// enqueues again from there and calls `play()`; the `stop()` removes an item whose
    /// `enqueue` crossed the reset, so nothing is played twice.
    case engineReset(lastPosition: RenderPosition?)
    /// Playing, the output stopped rendering and nothing said so: the render clock stood
    /// still, whether the engine stopped itself or says it runs. The renderer builds a new
    /// graph, and `engineReset` follows at once; this one is for the diagnostics, so a
    /// device's log tells a lost output from a configuration change. `inARow` counts the
    /// outputs lost with nothing rendered between them, this one included.
    case outputLost(inARow: Int)
}

/// The audio output (PLAN 6.9): one long-lived graph, player -> mixer, that plays queued
/// items back to back at 1x. The speed is a synthesis setting (the voice speaks at it), so
/// the renderer has none.
///
/// Implemented by `Playback` on `AVAudioEngine` and by a scripted fake in tests. Called by
/// `Listening`'s `PlaybackCoordinator` only. The audio session is not the renderer's
/// business: the coordinator activates it before `play` (PLAN 7) and observes its
/// notifications.
///
/// Invariants:
/// - **Playing or paused is a mode of the renderer, not of its queue.** It starts paused;
///   `play` and `pause` change it; an engine reset and a failed `play` leave it paused;
///   `stop`, `enqueue`, `truncate` and the end of the last item do not change it. While
///   playing, an item that is enqueued on an empty queue starts by itself as soon as its
///   first samples exist: that is how playback continues after a seek (`stop`, `enqueue`)
///   and after waiting for the network.
/// - `prepare` builds the graph and leaves it paused; calling it again when the graph
///   exists does nothing. Every other call prepares first if needed.
/// - `rebuild` throws the engine and its nodes away and builds new ones (at once, or when
///   the next call needs them if that fails), then sends `engineReset`. The coordinator
///   calls it when the audio session reports a media-services reset (PLAN 7), which the
///   renderer cannot see.
/// - `enqueue` returns at once. The renderer pulls each item's source in a task of its own
///   and plays what it gets behind everything queued before, so consecutive items play
///   without a gap, an overlap, a missing or a repeated sample. It keeps a bounded window
///   decoded ahead (`RendererLimits.decodeWindowSeconds`) and pulls more as playback
///   consumes it. Only `RendererLimits.scheduledHorizonSeconds` of that is handed to the
///   player node.
/// - `pause` pauses the engine and keeps it and the graph (PLAN 7: `engine.pause()`, never
///   `stop()`); the queue and the position survive, and `play` continues at the same
///   sample. The player node is the renderer's business: it may pause it, or stop it and
///   schedule again from the position on `play` (PLAN 7 says "pause the player node";
///   `Playback` stops it, see `AudioGraph`).
/// - `stop` empties the queue, cancels the pulls and forgets the position; the graph stays
///   prepared and the mode stays what it was. No event is sent for items removed by
///   `stop`, also not later by a callback of audio that was scheduled before it.
/// - `truncate` ends an item early, also the one playing: samples at and after `sample`
///   are not played. That is exact for samples beyond the scheduled horizon; inside it the
///   item ends as early as the renderer can make it. If the point has passed, the item ends
///   now. `finished` follows as for any end. An unknown or ended id changes nothing.
/// - `setOutputGain` sets the level of everything the renderer plays (0...1, clamped; 1 at
///   the start), on top of each item's own gain. The level moves there over `rampSeconds`
///   of rendered output without an audible step (0: at once), beginning no later than the
///   scheduled horizon after the call; the call does not wait for it. The level is kept
///   across items, `stop`, `pause` and a rebuilt graph until it is set again. A fade-out
///   (sleep timer, end of book: PLAN 6.9, 6.11) is `setOutputGain(0, rampSeconds:)`, then
///   `pause` or `stop` when the ramp is over, then `setOutputGain(1, rampSeconds: 0)`.
/// - `setBoost` makes everything the renderer plays louder or quieter by `decibels`, on top
///   of the output gain, and limits the peaks so that a louder voice does not distort (Book
///   Volume, decision 151); nil, the start, leaves the audio as it is. It takes effect at
///   once, without a break in what is heard, and is kept like the output gain.
/// - `position` is nil when nothing is queued, and may be nil while the item at the head
///   of the queue has not delivered its first chunk: the renderer learns from that chunk
///   which sample the source is positioned at. (`engineReset.lastPosition` likewise.)
///   While paused it is where `play` continues.
/// - Events of one item come in this order: `stalled` (only if it had nothing to play when
///   its turn came), `started`, then `stalled` / `recovered` pairs, then `finished` or
///   `failed`; an item may end while stalled. `events()` returns a new stream on every
///   call, which gets every event sent after the call returned; streams are independent,
///   buffer without limit, and end only when their consumer drops them or is canceled. A
///   consumer whose task was canceled calls `events()` again and reads `position()`.
/// - `play` throws when the graph cannot be built or the engine cannot be started and
///   leaves the renderer paused; it never traps. A `play` that returns means the engine is
///   rendering. The play after a reset for a lost output whose new graph lost its output
///   too, nothing rendered in between, throws as well: the output is gone for now, and the
///   caller stops with the error instead of starting graph after graph. A failed `play`
///   leaves no graph to start again: the next one starts a new graph.
/// - `isEngineRunning` is whether the engine is rendering right now: false while paused,
///   before the first `play`, and after the system stopped the engine (an interruption, a
///   route change). The play handler reads it before it reports "playing" (PLAN 7).
public protocol AudioRenderer: Sendable {
    func events() async -> AsyncStream<RendererEvent>
    func prepare() async throws
    /// Drop only the paused output graph, retaining queued audio and the sample cursor.
    func discardPausedGraph() async
    func rebuild() async
    func enqueue(_ item: RenderItem) async
    func truncate(_ item: RenderItemID, atSample sample: Int) async
    func play() async throws
    func pause() async
    func stop() async
    func setOutputGain(_ gain: Float, rampSeconds: TimeInterval) async
    func setBoost(_ decibels: Double?) async
    func position() async -> RenderPosition?
    var isEngineRunning: Bool { get async }
}
