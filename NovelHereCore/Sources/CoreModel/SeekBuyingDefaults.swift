import Foundation

// Numbers of PLAN.md 6.2, 6.3 and the hand-off of 6.7 that the planning module needs and
// other modules may need too. Each is defined once, here. The retry numbers of 6.5 and 6.7
// (recovery ladder, size ceiling, lower-config cap, downloads in flight) are in RetryDefaults.swift.

/// Every start of audio (Play, a jump, a speed or voice change after its retune step): "buy
/// in proportion to how long you stay" (PLAN 6.2; decision 85: one ramp for all of them).
public enum SeekBuyingDefaults {
    // The first piece is the voice's first request size (`FirstRequestSize`, design-2 §2.1);
    // build 1's "about 12 s of listening at the current speed" is gone (design-2 §2.3).

    /// Not a number of PLAN 6.2: while seeks keep coming, the first piece is worth at most
    /// this many characters, whatever the first request size. PLAN 12 lets 20 seeks buy at
    /// most 4,000 counted characters, which 180-character first pieces exceed (5,355
    /// measured at 3x in build 1). Of 20 seeks 3 s apart about 14 are served, the first two
    /// before the run is recognized: 100 characters for the others keeps the run near
    /// 3,500 at any speed. A seek the listener stays at gets its second piece after 3 s as
    /// always.
    public static let rapidFirstPieceCharacters = 100
    /// Not a number of PLAN 6.2: when whole sentences leave the first piece under this share
    /// of its size (a short sentence in front of a long one), the long sentence is taken too.
    /// Otherwise the audio would run out before the second piece can arrive.
    public static let firstPieceMinimumShare: Double = 0.5
    /// Playback must have run this long at the new place before a second piece is bought,
    /// and at a new speed or voice before the retune's First Request (decision 85).
    public static let secondPieceAfterSeconds: TimeInterval = 3
    /// Not a number of PLAN 6.2: while the ramp runs, the time stayed reaches the scheduler
    /// at least this often while audio is audible (and at `secondPieceAfterSeconds` itself),
    /// so the planner looks again within this long. A piece due at 3 s heard waits only
    /// while its need is still met at that next look (`AheadPlanner`: just in time).
    public static let stayRefreshSeconds: TimeInterval = 1
    /// "a second piece of ≤ 150–300 characters": 150 at 1x, growing with the speed to 300.
    public static let secondPieceCharacters = 150...300
    /// A piece must be expected to arrive this long before the queued audio runs out.
    public static let arrivalMarginSeconds: TimeInterval = 2
    /// After the second piece the ahead target is this many times the time stayed.
    public static let aheadGrowthFactor: Double = 4
    /// Not a number of PLAN 6.2: a piece bought while the target grows is worth at most this
    /// share of the target (and at least a second piece), so that what is stored stays within
    /// 1.5 × the target and an abandoned seek costs about what the plan states.
    public static let rampPieceShare: Double = 0.5
    /// The growth stops at the first-five-minutes figure of PLAN 6.3 (reached at about 75 s,
    /// so the part of the ahead buffer beyond it is never wanted in the first 60 s).
    public static let rampTargetSeconds: TimeInterval = 300

    /// Seek debounce: no request until the target has been stable this long.
    public static let debounceSeconds: TimeInterval = 0.6
    /// The longer debounce, from the third seek within `rapidSeekWindowSeconds`.
    public static let rapidDebounceSeconds: TimeInterval = 1.5
    public static let rapidSeekCount = 3
    public static let rapidSeekWindowSeconds: TimeInterval = 10
    /// Not a number of PLAN 6.2: request starts that seeking may use in any rolling 60 s -
    /// the first piece of every seek and the pieces that follow it at the new place
    /// (second piece, ramp) - so that seeking never uses up the 18 request starts of
    /// PLAN 6.5 (PLAN 12: "never empty the limiter"). 3 are left over, the most steady
    /// playback needs per minute (PLAN 6.1). First pieces come first: follow-up pieces
    /// get what seeks at the current pace leave free (`SeekDebouncer`).
    public static let maxSeekStartsPerMinute = 15
    public static let seekStartWindowSeconds: TimeInterval = 60
    /// Not a number of PLAN 6.2 either: while seeks keep coming (the 1.5 s debounce is in
    /// force), the first requests of two seeks are at least this far apart: the window
    /// shared out evenly, 60 / 15 = 4 s. A count alone would serve the first 15 seeks of a
    /// long run and then none for up to a minute, and the seek the listener finally stays
    /// at would be among those left waiting. Evenly spaced, no seek that is stayed at waits
    /// longer than this.
    public static let rapidSeekStartSpacingSeconds: TimeInterval =
        seekStartWindowSeconds / TimeInterval(maxSeekStartsPerMinute)
}

/// Seeds for run-time estimates, measured in docs/spikes/azure-measurements.md. Parameters
/// everywhere they are used; replaced by running estimates per config and voice.
public enum SynthesisSeeds {
    /// A piece of n characters is complete after about `latencyFixedSeconds` + n ×
    /// `latencyPerCharacterSeconds` (the planning figure, which covers every observation).
    public static let latencyFixedSeconds: TimeInterval = 0.5
    public static let latencyPerCharacterSeconds: TimeInterval = 0.010
    /// Audio of a piece of n characters: n × `audioSecondsPerCharacter` + `audioSecondsPerRequest`.
    public static let audioSecondsPerCharacter: TimeInterval = 0.200
    public static let audioSecondsPerRequest: TimeInterval = 0.84
    /// Seconds from sending a request to its first audio byte, before a config has measured
    /// its own (design-2 §2.3: the seed of the running p90). Azure's first byte barely
    /// depends on the length (the spike: 134-516 ms from 80 to 1,014 characters); this
    /// covers a check-less request on a warm connection with room to spare.
    public static let firstByteSeconds: TimeInterval = 0.9
    /// Not a number of the owner's. A ladder step plays from its first byte (PLAN 6.7 rule
    /// 5): it fits when the audio queued ahead of it lasts at least the first byte plus this
    /// margin. The one figure for a retune's First Request both ways: it waits for 3 s
    /// heard while the step's audio would still fit it at the planner's next look, and it
    /// is bought ahead (`.playback`), not awaited, when it fits as it is sent. A whole
    /// step of 20 characters × the speed lasts about 4 s plus Azure's silences (0.84 s per
    /// request at 1x, measured at 1x only), so at 3 s heard it fits with about 0.6 s to
    /// spare; a step cut short by a sentence end goes just in time instead.
    public static let firstByteMarginSeconds: TimeInterval = 0.3
}

/// The hand-off from the on-device voice back to the cloud voice (PLAN 6.7).
public enum HandoffDefaults {
    /// Lead = last check round trip + expected latency of the piece + this margin.
    public static let leadMarginSeconds: TimeInterval = 2
    /// A late cloud piece re-sets the target once, with the lead multiplied by this.
    public static let lateLeadMultiplier: Double = 2
    /// How many times the target may be re-set.
    public static let maxRetargets = 1
}
