import Foundation

// Numbers from PLAN.md that more than one module needs. Each is defined once, here; the
// modules' own constants refer to these.

/// "每次请求字数" (PLAN 6.2): characters of TTS text in one synthesis request. Since
/// design-2 §2.1 this is "Later Requests" (后续请求), the size of every request after the
/// first ones (`FirstRequestSize`).
public enum RequestSize {
    /// Limits of Azure's setting (decision 96: was 50…1,000). Azure limits a request by
    /// its audio, 10 minutes, not by characters; `AzureRequestLimits` keeps a request
    /// under that at slow speeds.
    public static let range = 50...2_000
    /// The step of the setting's stepper.
    public static let step = 50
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

    /// The most any provider's setting allows (decision 96: the OpenAI speech API's
    /// `input` limit); what the planners and the gate accept. `range` is Azure's setting.
    public static let largestRange = 50...4_096

    public static func clamped(_ characters: Int, to range: ClosedRange<Int>) -> Int {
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

/// The ladder after a speed change or an audio-affecting voice change (design-2 §2.2;
/// requests-6 decision 50): not settings.
public enum RetuneDefaults {
    /// The first request after the change at 1x: about this many characters (whole
    /// sentences), the current sentence from its start. It grows with the speed
    /// (`firstStepCharacters(atSpeed:)`).
    public static let firstStepCharacters = 20

    /// The first request after the change at `speed` (decision 85): `firstStepCharacters` ×
    /// the speed, rounded (10 at 0.5x, 20 at 1x, 40 at 2x, 60 at 3x), so that it lasts about
    /// as long at every speed (about 4.8 s with the request's padding) and the First Request
    /// can wait for 3 s heard behind it. A piece is whole sentences: the sentence at the
    /// playhead is sent whole when it is longer. A speed that is not a positive number
    /// counts as 1x.
    public static func firstStepCharacters(atSpeed speed: Double) -> Int {
        let speed = speed.isFinite && speed > 0 ? speed : 1
        return max(Int((Double(firstStepCharacters) * speed).rounded()), 1)
    }
}

/// "Play First" / 优先播放 as build 6 stored it (FINAL v4): Current or Downloads. Legacy:
/// read only by the schema step that made `PlayFirstOrder` (`listening.playFirstOrder`),
/// never written again. `PlayFirstOrder(legacy:)` maps it.
public enum PlayFirst: String, Sendable, Hashable, Codable, CaseIterable {
    case current
    case downloads

    public static let `default` = PlayFirst.current
}

/// A source of audio for a sentence, as Play First orders them (requests-6 decision 51).
/// The on-device voice is not one of them: it always comes last.
public enum PlaybackSource: String, Sendable, Hashable, Codable, CaseIterable {
    /// The current voice at its speed: stored audio (the short-term buffer or a download
    /// made with them) or live from the cloud.
    case current
    /// Short-term audio made earlier with another voice or another speed.
    case buffer
    /// Downloads made with another voice or another speed.
    case downloads
}

/// "Play First" / 优先播放 (requests-6 decision 51): the order the sources are tried in for
/// each sentence, a permutation of every `PlaybackSource`. Stored as a JSON array of raw
/// values (`ListeningSettings.playFirstOrder`).
public struct PlayFirstOrder: Sendable, Hashable, Codable {
    /// Every source once, first first.
    public let sources: [PlaybackSource]

    /// Current, Short-term Buffer, Downloads.
    public static let `default` = PlayFirstOrder(sources: [.current, .buffer, .downloads])

    /// `sources` without duplicates, with the missing ones appended in the default order.
    public init(_ sources: [PlaybackSource]) {
        var seen: Set<PlaybackSource> = []
        var result = sources.filter { seen.insert($0).inserted }
        for source in PlaybackSource.allCases where !seen.contains(source) { result.append(source) }
        self.sources = result
    }

    private init(sources: [PlaybackSource]) {
        self.sources = sources
    }

    /// Build 6's two choices: Downloads first is Downloads, Current, Buffer.
    public init(legacy: PlayFirst) {
        self = legacy == .downloads ? PlayFirstOrder([.downloads, .current, .buffer]) : .default
    }

    /// Raw values, each read by itself: unknown ones and duplicates are dropped.
    public init(rawValues: [String]) {
        self.init(rawValues.compactMap(PlaybackSource.init(rawValue:)))
    }

    public var rawValues: [String] { sources.map(\.rawValue) }

    /// Whether `source` comes before `other`.
    public func ranks(_ source: PlaybackSource, above other: PlaybackSource) -> Bool {
        (sources.firstIndex(of: source) ?? 0) < (sources.firstIndex(of: other) ?? 0)
    }

    /// The sources before `source`, in order.
    public func above(_ source: PlaybackSource) -> [PlaybackSource] {
        Array(sources.prefix { $0 != source })
    }

    /// The sources after `source`, in order.
    public func below(_ source: PlaybackSource) -> [PlaybackSource] {
        guard let index = sources.firstIndex(of: source) else { return [] }
        return Array(sources[(index + 1)...])
    }

    /// The order after a move in a list (`onMove`'s offsets).
    public func moved(fromOffsets offsets: IndexSet, toOffset destination: Int) -> PlayFirstOrder {
        var moving: [PlaybackSource] = []
        var rest: [PlaybackSource] = []
        var insertAt = destination
        for (index, source) in sources.enumerated() {
            if offsets.contains(index) {
                moving.append(source)
                if index < destination { insertAt -= 1 }
            } else {
                rest.append(source)
            }
        }
        rest.insert(contentsOf: moving, at: min(max(insertAt, 0), rest.count))
        return PlayFirstOrder(rest)
    }

    /// `source` one place up (`up`) or down; unchanged at the end.
    public func moving(_ source: PlaybackSource, up: Bool) -> PlayFirstOrder {
        guard let index = sources.firstIndex(of: source) else { return self }
        let target = up ? index - 1 : index + 1
        guard sources.indices.contains(target) else { return self }
        var result = sources
        result.swapAt(index, target)
        return PlayFirstOrder(result)
    }

    /// Downloads come before Current.
    public var playsDownloadsFirst: Bool { ranks(.downloads, above: .current) }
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
