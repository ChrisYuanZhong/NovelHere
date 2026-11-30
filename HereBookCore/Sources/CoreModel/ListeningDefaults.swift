import Foundation

// Numbers from PLAN.md that more than one module needs. Each is defined once, here; the
// modules' own constants refer to these.

/// "每次请求字数" (PLAN 6.2): characters of TTS text in one synthesis request. Since
/// design-2 §2.1 this is "Later Requests" (后续请求), the size of every request after the
/// first ones (`FirstRequestSize`).
public enum RequestSize {
    /// Limits of the user setting.
    public static let range = 50...1000
    /// Used when a config has neither a size the user set nor a `maxWordCount`
    /// (design-2 §2.1; build 1 used 300).
    public static let defaultCharacters = 1000
    /// PLAN 6.7: the largest first piece after trouble (rule 3), the size of every probe,
    /// the piece size in strict mode (rule 6) and the floor of the size ceiling (rule 4).
    public static let smallPieceCharacters = 80
    /// The longest sentence `SentenceSplitter` produces. A piece is whole sentences, so one
    /// sentence may exceed a size cap: this is the most a piece under a smaller cap can hold,
    /// and what `CloudGate.beginText` accepts on any permit (PLAN 6.2, 6.7 rule 3).
    public static let longestSentenceCharacters = 150

    public static func clamped(_ characters: Int) -> Int {
        min(max(characters, range.lowerBound), range.upperBound)
    }
}

/// "First Request" (首次请求, design-2 §2.1): the size of the first request into text
/// with no stored audio, per config. A config without one uses the default. In use it is
/// never more than the config's later size (`min(first, later)`).
public enum FirstRequestSize {
    /// Limits of the user setting.
    public static let range = 50...500
    /// The step of the setting's stepper.
    public static let step = 10
    public static let defaultCharacters = 100

    public static func clamped(_ characters: Int) -> Int {
        min(max(characters, range.lowerBound), range.upperBound)
    }
}

/// The ladder after a speed or voice change while playing (design-2 §1.4, §2.2): not
/// settings.
public enum RetuneDefaults {
    /// The first request after the change is about this many characters (whole sentences).
    public static let firstStepCharacters = 20
    /// The new audio starts at the first unit boundary at least this far ahead of the
    /// playhead.
    public static let cutLeadSeconds: TimeInterval = 1.0
    /// The playing item is cut only at a boundary at least this far ahead when the new
    /// audio arrives.
    public static let cutMarginSeconds: TimeInterval = 0.3
}

/// "Play First" / 优先播放 (FINAL v4): which audio plays first for a sentence.
/// `current`: the current voice and speed, from stored audio or live from the cloud; a
/// download covering the sentence plays only when the cloud cannot. `downloads`: a
/// download covering the sentence plays first, whatever voice or speed made it. The
/// on-device voice comes last in both. Stored as the raw value
/// (`ListeningSettings.playFirst`).
public enum PlayFirst: String, Sendable, Hashable, Codable, CaseIterable {
    case current
    case downloads

    public static let `default` = PlayFirst.current
}

/// Named buffer thresholds (PLAN 6.3), in seconds of listening.
public enum BufferThresholds {
    public static let lowWaterSeconds: TimeInterval = 60
    public static let urgentSeconds: TimeInterval = 30
    /// A refill deficit above this allows a second playback request in flight.
    public static let refillDeficitSeconds: TimeInterval = 120
}

/// Requests in flight for one config while it is `healthy` (PLAN 6.3). In every other
/// state it is one (PLAN 6.7 rule 3), which `CloudGate` enforces.
public enum InFlightDefaults {
    /// Playback requests at steady state.
    public static let playbackSteady = 1
    /// Playback requests while below `lowWater` or refilling a deficit over 2 minutes.
    public static let playbackRefilling = 2
    /// One more for an interactive (seek / cold start) request.
    public static let interactiveExtra = 1
}

/// Defaults of the two editable per-config limits (PLAN 5.3), from Azure's free tier.
public enum ProviderLimitDefaults {
    public static let requestsPerMinute = 20
    /// Request starts left unused for clock and window-boundary error (PLAN 6.5): 20 -> 18.
    public static let rateLimitSafetyMargin = 2
    /// Counted characters per month. Display only; nothing is blocked by it.
    public static let monthlyAllowance = 500_000
}
