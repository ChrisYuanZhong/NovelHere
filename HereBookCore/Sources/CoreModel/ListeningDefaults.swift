import Foundation

// Numbers from PLAN.md that more than one module needs. Each is defined once, here; the
// modules' own constants refer to these.

/// "每次请求字数" (PLAN 6.2): characters of TTS text in one synthesis request.
public enum RequestSize {
    /// Limits of the user setting.
    public static let range = 50...1000
    /// Used when a config has no `maxWordCount`.
    public static let defaultCharacters = 300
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
