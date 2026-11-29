import Foundation

/// What may be bought with one text request, as plain numbers (PLAN 6.7). It is the one
/// value that goes from the module that decides whether anything may be sent (`TTSControl`:
/// `CloudGate` puts it on every `TextPermit`) to the module that decides what to send
/// (`TTSPlanning`: `AheadPlanner`, `HandoffPlanner`). The caller hands it over unchanged;
/// neither module knows the other.
public struct PlanningCaps: Sendable, Hashable {
    /// Maximum characters for the next piece: 80 for the first text after trouble (rule 3),
    /// the recovery ladder, 150 / 80 in careful / strict mode (rule 6), 80 for a probe, 300
    /// for a lower config (see `lowerConfigWhileHigherIsRateLimited`), otherwise the user's
    /// request size. Nil = no cap. A single sentence longer than the cap is still sent whole.
    public var maxPieceCharacters: Int?
    /// The size ceiling of rule 4 while it is in force (max(80, S / 2) for 10 minutes after
    /// losing a piece of size S). No planned piece exceeds it. Nil = none.
    public var sizeCeiling: Int?
    /// Maximum requests in flight, all classes together: 1 in every state except `healthy`
    /// (rule 3). Overrides the in-flight numbers of PLAN 6.3 and the staged buying after a
    /// seek. Nil = the numbers of PLAN 6.3.
    public var maxRequestsInFlight: Int?
    /// Whether the far part of the ahead buffer and buffering jobs may send requests (false
    /// in careful and strict mode, outside `healthy` while playback needs the link, while
    /// a lower config stands in for one that is only rate-limited, and on Wi-Fi-only
    /// without Wi-Fi).
    public var allowsDownloads: Bool
    /// Listening seconds ahead of the playhead that may be bought at most. Nil = the user's
    /// setting.
    public var maxAheadSeconds: TimeInterval?
    /// Rule 3, for the first text after trouble only: the characters the last response
    /// actually delivered before it was cut. The piece is no larger; 0 leaves one sentence.
    /// Nil = not known or not applicable.
    public var lastDeliveredCharacters: Int?

    public init(
        maxPieceCharacters: Int? = nil,
        sizeCeiling: Int? = nil,
        maxRequestsInFlight: Int? = nil,
        allowsDownloads: Bool = true,
        maxAheadSeconds: TimeInterval? = nil,
        lastDeliveredCharacters: Int? = nil
    ) {
        self.maxPieceCharacters = maxPieceCharacters
        self.sizeCeiling = sizeCeiling
        self.maxRequestsInFlight = maxRequestsInFlight
        self.allowsDownloads = allowsDownloads
        self.maxAheadSeconds = maxAheadSeconds
        self.lastDeliveredCharacters = lastDeliveredCharacters
    }

    /// `healthy`, no ceiling: the user's settings decide.
    public static let none = PlanningCaps()

    /// PLAN 6.7: while a lower config plays because a higher one is only rate-limited, it
    /// buys at most about 2 minutes ahead in pieces of at most 300 characters.
    public static let lowerConfigWhileHigherIsRateLimited = PlanningCaps(
        maxPieceCharacters: RetryDefaults.lowerConfigPieceCharacters,
        maxAheadSeconds: RetryDefaults.lowerConfigAheadSeconds
    )

    /// `wanted` characters after `maxPieceCharacters`, `sizeCeiling` and
    /// `lastDeliveredCharacters`; at least 1, so that a piece is always one sentence or more.
    public func pieceLimit(_ wanted: Int) -> Int {
        max(min(wanted, maxPieceCharacters ?? Int.max, sizeCeiling ?? Int.max, lastDeliveredCharacters ?? Int.max), 1)
    }
}
