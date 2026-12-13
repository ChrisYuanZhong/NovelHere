import CoreModel
import Foundation

/// The figures and warnings of the Download sheet's estimate (design-3 §3.5). Pure; it
/// informs and never blocks (PLAN 6.6). Every figure is "≈". Replaces build 1's
/// `BufferEstimate`.
///
/// Figures count holes only: the text the starting voice has not stored yet at the job
/// speed. The caller (the facade's download planner) supplies the range's characters, what
/// is already stored, the voice's pace, the key's allowance and use, and the device's free
/// space; the warnings are values the app words.
public struct DownloadEstimate: Sendable, Hashable {
    /// The markup `<prosody rate="1.35">…</prosody>` adds to a request, in counted
    /// characters (design-2 §1.3). The facade measures the exact wrappers of a voice with
    /// `SSMLBuilder` and passes them as `markupPerRequest`; this is the default for the
    /// rate alone.
    public static let prosodyRateMarkup = 31
    /// The share of the monthly allowance at which the sheet warns.
    public static let largeShareWarning = 0.5
    /// Free space kept clear of the estimate: a smaller margin warns.
    public static let freeSpaceMarginBytes: Int64 = 500_000_000
    /// A download estimated longer than this, with a request size under
    /// `slowRequestSize`, suggests a larger request size.
    public static let slowDownloadSeconds: TimeInterval = 45 * 60
    public static let slowRequestSize = 700
    /// Download starts per minute never exceed the limiter's share for downloads: this at
    /// the default limit (12 of the limiter's 18), else `Inputs.maxStartsPerMinute`.
    public static let maxStartsPerMinute = RetryDefaults.downloadMaxStartsPerMinute

    /// How long the voice's service takes to make a request (owner question 20).
    public enum SynthesisTime: Sendable, Hashable {
        /// Azure's planning figure: 0.5 s + 0.010 s a character
        /// (`SynthesisSeeds.latencyFixedSeconds`, `latencyPerCharacterSeconds`).
        case azure
        /// The voice's own, measured on its whole answers: seconds from sending to the
        /// last byte per character sent.
        case measured(secondsPerCharacter: Double)
        /// Another service's voice not measured yet: the time is not known, and the sheet
        /// shows "–". Azure's figure would say 45 minutes for a slow server that takes 34
        /// hours.
        case unmeasured
    }

    public struct Inputs: Sendable, Hashable {
        /// The listening seconds asked for; nil is "Rest of Book".
        public var requestedSeconds: Double?
        /// Estimated TTS characters from the start to the end of the book.
        public var restOfBookCharacters: Double
        /// TTS characters of the range not stored yet for the starting fingerprint.
        public var holeCharacters: Int
        /// Listening seconds of the starting fingerprint's pieces already stored in the range.
        public var alreadyDownloadedSeconds: TimeInterval
        public var pace: DownloadPace
        /// Counted characters per TTS character (about 1: every character counts once,
        /// decision 98), sampled with `BillableCounter`.
        public var countedRatio: Double
        /// Counted characters of markup per request: `prosodyRateMarkup` at a speed other
        /// than 1x, plus the express-as wrapper when a style is set; 0 at 1x with no style.
        public var markupPerRequest: Int
        /// The voice's (later) request size; a download uses no ramp.
        public var requestSize: Int
        /// The key's monthly allowance in counted characters; nil for a key with none
        /// (Standard S0, or the allowance off).
        public var monthlyAllowance: Int?
        /// The service itself turns the key away when the allowance runs out, so the voice's
        /// quota state then moves the download on or makes it wait: Azure, whose Free (F0)
        /// allowance is the 500,000 the sheet counts against. False for the number set on an
        /// OpenAI-compatible voice, which NovelHere only counts against and never stops at
        /// (decision 96; PLAN 6.6).
        public var serviceEnforcesAllowance: Bool
        /// Counted characters used this month on the key: committed + lost + pending.
        public var usedThisMonth: Int
        /// The output format's bytes per second (6,000 at 48 kbit/s, 12,000 at 96).
        public var bytesPerSecond: Int
        /// `volumeAvailableCapacityForImportantUsage`; nil when unknown.
        public var freeBytes: Int64?
        /// Audio plays now: downloads keep 1 request in flight instead of 2.
        public var isAudioPlaying: Bool
        /// The download starts the key's limiter allows per minute
        /// (`RateLimiterConfiguration.downloadMaxStartsPerWindow`), where the caller knows
        /// them; `DownloadEstimate.maxStartsPerMinute`, the default limit's, otherwise.
        public var maxStartsPerMinute: Int
        /// The voice's Requests at Once (the key's cap on requests in flight); nil: none.
        public var maxRequestsAtOnce: Int?
        /// Another download is unfinished: this one starts after it.
        public var hasUnfinishedDownload: Bool
        /// The starting voice is in a quota state (every config was): its name.
        public var startingVoiceMayBeOut: String?
        /// Another voice can take over when the quota runs out.
        public var canFailOver: Bool
        /// How long the voice takes to make a request.
        public var synthesisTime: SynthesisTime

        public init(
            requestedSeconds: Double?, restOfBookCharacters: Double, holeCharacters: Int,
            alreadyDownloadedSeconds: TimeInterval = 0, pace: DownloadPace, countedRatio: Double,
            markupPerRequest: Int = 0, requestSize: Int, monthlyAllowance: Int? = ProviderLimitDefaults.monthlyAllowance,
            serviceEnforcesAllowance: Bool = true, usedThisMonth: Int = 0, bytesPerSecond: Int = 6_000,
            freeBytes: Int64? = nil, isAudioPlaying: Bool = false,
            maxStartsPerMinute: Int = DownloadEstimate.maxStartsPerMinute, maxRequestsAtOnce: Int? = nil,
            hasUnfinishedDownload: Bool = false, startingVoiceMayBeOut: String? = nil,
            canFailOver: Bool = false, synthesisTime: SynthesisTime = .azure
        ) {
            self.requestedSeconds = requestedSeconds
            self.restOfBookCharacters = restOfBookCharacters
            self.holeCharacters = holeCharacters
            self.alreadyDownloadedSeconds = alreadyDownloadedSeconds
            self.pace = pace
            self.countedRatio = countedRatio
            self.markupPerRequest = markupPerRequest
            self.requestSize = requestSize
            self.monthlyAllowance = monthlyAllowance
            self.serviceEnforcesAllowance = serviceEnforcesAllowance
            self.usedThisMonth = usedThisMonth
            self.bytesPerSecond = bytesPerSecond
            self.freeBytes = freeBytes
            self.isAudioPlaying = isAudioPlaying
            self.maxStartsPerMinute = maxStartsPerMinute
            self.maxRequestsAtOnce = maxRequestsAtOnce
            self.hasUnfinishedDownload = hasUnfinishedDownload
            self.startingVoiceMayBeOut = startingVoiceMayBeOut
            self.canFailOver = canFailOver
            self.synthesisTime = synthesisTime
        }
    }

    /// Plain sentences in the Estimate footer, each with an icon; never color alone.
    public enum Warning: Sendable, Hashable {
        /// "This download uses about 108% of the monthly allowance." (share ≥ 50%).
        case largeShare(Double)
        /// More than this month has left of an allowance the service enforces (Azure's).
        /// `canFailOver`: "…goes on with the next voice in your list, or waits for next
        /// month"; otherwise "…waits for next month".
        case moreThanLeftThisMonth(canFailOver: Bool)
        /// More than this month has left of an allowance only NovelHere counts (an
        /// OpenAI-compatible voice's): "NovelHere doesn't stop the download when it runs
        /// out; the service's own limits apply."
        case moreThanLeftThisMonthNotEnforced
        /// The size is more than the free space less 500 MB.
        case lowSpace
        /// Over 45 minutes at a request size under 700 (only with a known time).
        case slowRequestSize
        /// Starts after the downloads before it finish.
        case queued
        /// The starting voice may be out of quota.
        case startingVoiceMayBeOut(voice: String)
    }

    /// min(requested, rest of the book), in listening seconds.
    public var listeningSeconds: TimeInterval
    public var alreadyDownloadedSeconds: TimeInterval
    /// Hole TTS characters.
    public var characters: Int
    /// Requests the holes take at the request size.
    public var requests: Int
    /// What the service counts: characters × counted ratio + markup × requests.
    public var countedCharacters: Int
    /// countedCharacters ÷ the allowance; nil for a key with none (no Monthly Allowance row).
    public var allowanceShare: Double?
    public var usedThisMonth: Int
    /// The allowance less what is used, never negative; nil with no allowance.
    public var leftThisMonth: Int?
    public var downloadBytes: Int64
    public var freeBytes: Int64?
    /// Time to download the holes; nil when the voice's time is not measured yet
    /// (`SynthesisTime.unmeasured`).
    public var downloadSeconds: TimeInterval?
    /// The pace is a seed never measured on the book's script (a Korean or a non-CJK
    /// book): the sheet adds "(estimated)".
    public var isPaceEstimated: Bool
    public var warnings: [Warning]

    public init(_ inputs: Inputs) {
        let pace = inputs.pace
        let rest = max(inputs.restOfBookCharacters.isFinite ? inputs.restOfBookCharacters : 0, 0)
        let restSeconds = pace.listeningSeconds(forCharacters: rest)
        listeningSeconds = DownloadRange.effectiveSeconds(hours: inputs.requestedSeconds.map { $0 / 3600 }, restOfBookSeconds: restSeconds)
            ?? 0
        alreadyDownloadedSeconds = max(inputs.alreadyDownloadedSeconds, 0)
        let holes = max(inputs.holeCharacters, 0)
        characters = holes
        let size = max(inputs.requestSize, 1)
        requests = holes == 0 ? 0 : (holes + size - 1) / size
        let ratio = inputs.countedRatio.isFinite && inputs.countedRatio > 0 ? inputs.countedRatio : 1
        let counted = (Double(holes) * ratio).rounded(.up) + Double(max(inputs.markupPerRequest, 0) * requests)
        countedCharacters = Int(counted)
        usedThisMonth = max(inputs.usedThisMonth, 0)
        if let allowance = inputs.monthlyAllowance, allowance > 0 {
            allowanceShare = counted / Double(allowance)
            leftThisMonth = max(allowance - usedThisMonth, 0)
        } else {
            allowanceShare = nil
            leftThisMonth = nil
        }
        // Audio to buy: the holes at the speed, plus the closing silence of each request.
        let audioSeconds = pace.listeningSeconds(forCharacters: Double(holes))
            + Double(requests) * SynthesisSeeds.audioSecondsPerRequest / pace.speed
        downloadBytes = Int64((audioSeconds * Double(max(inputs.bytesPerSecond, 0))).rounded())
        freeBytes = inputs.freeBytes
        switch inputs.synthesisTime {
        case .unmeasured:
            downloadSeconds = requests == 0 ? 0 : nil
        case .azure, .measured:
            downloadSeconds = Self.downloadSeconds(
                requests: requests, requestSize: size, isAudioPlaying: inputs.isAudioPlaying,
                maxStartsPerMinute: inputs.maxStartsPerMinute, maxRequestsAtOnce: inputs.maxRequestsAtOnce,
                synthesisTime: inputs.synthesisTime)
        }
        isPaceEstimated = pace.source.isEstimated

        var warnings: [Warning] = []
        if let share = allowanceShare, share >= Self.largeShareWarning { warnings.append(.largeShare(share)) }
        if let left = leftThisMonth, countedCharacters > left {
            warnings.append(inputs.serviceEnforcesAllowance
                ? .moreThanLeftThisMonth(canFailOver: inputs.canFailOver) : .moreThanLeftThisMonthNotEnforced)
        }
        if let free = inputs.freeBytes, downloadBytes > free - Self.freeSpaceMarginBytes { warnings.append(.lowSpace) }
        if let downloadSeconds, downloadSeconds > Self.slowDownloadSeconds, inputs.requestSize < Self.slowRequestSize {
            warnings.append(.slowRequestSize)
        }
        if inputs.hasUnfinishedDownload { warnings.append(.queued) }
        if let voice = inputs.startingVoiceMayBeOut { warnings.append(.startingVoiceMayBeOut(voice: voice)) }
        self.warnings = warnings
    }

    /// Download starts per minute: min(12, 60 × in flight ÷ the time of one request), with 2
    /// in flight, or 1 while audio plays (design-3 §3.5), never more than the voice's
    /// Requests at Once. A request takes 0.5 + 0.010 × size seconds on Azure, and the measured
    /// seconds per character × size on another service's voice (owner question 20); an
    /// unmeasured voice is timed as Azure here (the estimate shows no time for it). 12 is
    /// `maxStartsPerMinute`, the limiter's share for downloads at the default limit.
    public static func startsPerMinute(
        requestSize: Int, isAudioPlaying: Bool, maxStartsPerMinute: Int = DownloadEstimate.maxStartsPerMinute,
        maxRequestsAtOnce: Int? = nil, synthesisTime: SynthesisTime = .azure
    ) -> Double {
        let wanted = isAudioPlaying ? RetryDefaults.downloadMaxInFlightWhilePlaying : RetryDefaults.downloadMaxInFlight
        let inFlight = Double(min(wanted, max(maxRequestsAtOnce ?? wanted, 1)))
        let size = Double(max(requestSize, 1))
        let latency: Double
        switch synthesisTime {
        case .measured(let perCharacter) where perCharacter.isFinite && perCharacter > 0:
            latency = perCharacter * size
        case .azure, .measured, .unmeasured:
            latency = SynthesisSeeds.latencyFixedSeconds + SynthesisSeeds.latencyPerCharacterSeconds * size
        }
        return min(Double(max(maxStartsPerMinute, 1)), 60 * inFlight / latency)
    }

    public static func downloadSeconds(
        requests: Int, requestSize: Int, isAudioPlaying: Bool, maxStartsPerMinute: Int = DownloadEstimate.maxStartsPerMinute,
        maxRequestsAtOnce: Int? = nil, synthesisTime: SynthesisTime = .azure
    ) -> TimeInterval {
        guard requests > 0 else { return 0 }
        let starts = startsPerMinute(
            requestSize: requestSize, isAudioPlaying: isAudioPlaying, maxStartsPerMinute: maxStartsPerMinute,
            maxRequestsAtOnce: maxRequestsAtOnce, synthesisTime: synthesisTime)
        return Double(requests) / starts * 60
    }

    /// The markup of one request at `speed` with no other wrapper: the prosody rate at any
    /// speed but 1x. A Fixed Speed voice is made at 1x and gets none.
    static func rateMarkup(speed: Double) -> Int {
        speed == 1 ? 0 : prosodyRateMarkup
    }
}
