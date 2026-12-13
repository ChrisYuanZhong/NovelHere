import CoreModel
import Foundation

/// A server voice of any provider (decision 96): what the scheduler, the gate, downloads
/// and usage take, so that none of them holds a provider's own rules. Each case keeps its
/// provider's settings; what the listening pipeline needs of a voice is asked here.
public enum CloudVoiceConfig: Sendable, Equatable {
    case azure(AzureVoiceConfig)
    case openAICompatible(OpenAICompatibleVoiceConfig)

    public var azure: AzureVoiceConfig? {
        if case .azure(let config) = self { config } else { nil }
    }

    public var openAICompatible: OpenAICompatibleVoiceConfig? {
        if case .openAICompatible(let config) = self { config } else { nil }
    }

    /// The connection's identity (`HostKey`): an Azure speech host, or a server's origin
    /// ("http://192.168.1.10:8000").
    public var host: String {
        switch self {
        case .azure(let config): config.host
        case .openAICompatible(let config): config.host
        }
    }

    /// The name sent as the voice, for logs and descriptions.
    public var voice: String {
        switch self {
        case .azure(let config): config.voice
        case .openAICompatible(let config): config.voice
        }
    }

    public var fingerprint: VoiceFingerprint {
        switch self {
        case .azure(let config): config.fingerprint
        case .openAICompatible(let config): config.fingerprint
        }
    }

    /// The voice makes the speed: false for a Fixed Speed voice (an Azure voice without
    /// prosody, a server that doesn't honor `speed`), which always speaks at 1×.
    public var supportsSpeed: Bool {
        switch self {
        case .azure(let config): config.supportsProsody
        case .openAICompatible(let config): config.sendsSpeed
        }
    }

    /// The speeds the voice makes when it `supportsSpeed` (`speedRange(ofFamily:)`).
    public var speedRange: ClosedRange<Double> {
        Self.speedRange(ofFamily: fingerprint.serviceFamily)
    }

    /// The speed made into the audio, the multiplier form ("1.35"); nil at 1×.
    public var serverRate: String? {
        switch self {
        case .azure(let config): config.serverRate
        case .openAICompatible(let config): config.serverRate
        }
    }

    /// The voice asked at `rate`, `PlaybackRate.ssmlRate` of the speed (nil at 1×): set for
    /// a voice that `supportsSpeed`, dropped for a Fixed Speed voice.
    public func withServerRate(_ rate: String?) -> CloudVoiceConfig {
        switch self {
        case .azure(var config):
            config.serverRate = config.supportsProsody ? rate : nil
            return .azure(config)
        case .openAICompatible(var config):
            config.serverRate = config.sendsSpeed ? rate : nil
            return .openAICompatible(config)
        }
    }

    /// The later request size the row falls back to without the user's own.
    public var maxRequestCharacters: Int {
        switch self {
        case .azure(let config): config.maxRequestCharacters
        case .openAICompatible(let config): config.maxRequestCharacters
        }
    }

    /// The sizes "Later Requests" may take: Azure's 50…2,000, or up to the OpenAI API's
    /// `input` limit.
    public var requestSizeRange: ClosedRange<Int> {
        switch self {
        case .azure: RequestSize.range
        case .openAICompatible: OpenAICompatibleVoiceConfig.requestSizeRange
        }
    }

    /// The most audio a request may be expected to make (`AzureRequestLimits`); nil when
    /// the provider sets no such limit.
    public var maxAudioSecondsPerRequest: TimeInterval? {
        switch self {
        case .azure: AzureRequestLimits.plannedAudioSeconds
        case .openAICompatible: nil
        }
    }

    /// The service itself turns the key away when the monthly allowance the usage meter
    /// counts against runs out: Azure's Free (F0) 500,000 characters, after which its
    /// persistent 429s make the voice `quotaSuspected` (`ProviderHealth`). An
    /// OpenAI-compatible voice's Monthly Allowance is a number the user set that nothing
    /// stops at (decision 96); only the server's own refusals do. Nothing in NovelHere
    /// enforces either allowance (PLAN 6.6): the Download sheet words its warning by this.
    public var serviceEnforcesMonthlyAllowance: Bool {
        switch self {
        case .azure: true
        case .openAICompatible: false
        }
    }

    /// "Requests at Once" of the voice (`KeyTerms.maxRequestsAtOnce`); nil for Azure.
    public var maxRequestsAtOnce: Int? {
        openAICompatible?.maxRequestsAtOnce
    }

    /// What a request of `text` counts toward usage: Azure's billing estimate
    /// (`BillableCounter`), or the characters sent.
    public func countedCharacters(for text: String) -> Int {
        switch self {
        case .azure(let config): BillableCounter.count(text: text, config: config)
        case .openAICompatible: OpenAICompatibleVoiceConfig.countedCharacters(text)
        }
    }

    /// What a piece's text counts as it is escaped and sent, without the request's markup:
    /// what the Download sheet adds up per sentence.
    public func countedText(_ text: String) -> Int {
        switch self {
        case .azure: BillableCounter.count(voiceContent: SSMLBuilder.escape(text))
        case .openAICompatible: OpenAICompatibleVoiceConfig.countedCharacters(text)
        }
    }

    /// What every request counts beyond its text (Azure's style, rate and language markup);
    /// 0 for an OpenAI-compatible server.
    public var countedPerRequest: Int {
        countedCharacters(for: "")
    }

    /// How long a text request may go without a byte (`TextRequestTimeouts.idleSeconds`):
    /// `RetryDefaults.idleTimeoutSeconds` for Azure, which streams; the voice's own for an
    /// OpenAI-compatible server, which may make the whole answer first.
    public var idleTimeoutSeconds: TimeInterval {
        switch self {
        case .azure: RetryDefaults.idleTimeoutSeconds
        case .openAICompatible(let config): config.responseTimeoutSeconds
        }
    }

    /// What the server judges a request by, besides the key: the voice without the fields
    /// only the app reads (the voice list, the request sizes, the limits, the timeout, the
    /// format's legacy `ratePercent`) and without the speed, which the roster sets. Two voices that
    /// differ here are asked differently (another model, voice, format, URL path, style or
    /// extra field), so an edit between them is an edit of the voice's settings
    /// (`CloudGate.register`'s `settingsChanged`).
    public var requestSettings: CloudVoiceConfig {
        switch self {
        case .azure(var config):
            config.voiceChoices = []
            config.serverRate = nil
            config.maxRequestCharacters = AzureVoiceConfig.defaultMaxRequestCharacters
            config.legacyRatePercent = nil
            config.limits = AzureVoiceConfig.Limits()
            return .azure(config)
        case .openAICompatible(var config):
            config.voiceChoices = []
            config.serverRate = nil
            config.maxRequestCharacters = OpenAICompatibleVoiceConfig.defaultRequestCharacters
            config.responseTimeoutSeconds = OpenAICompatibleVoiceConfig.defaultResponseTimeoutSeconds
            config.maxRequestsAtOnce = nil
            return .openAICompatible(config)
        }
    }

    /// The voice of `frozen` (a download's settings, PLAN design-3 §6.1) on this config's
    /// connection: every field that changes the audio from `frozen`, every field that says
    /// where and how to ask from this one (they can't be edited, or don't change the
    /// audio). Nil when the two are of different providers.
    public func withFrozenVoice(_ frozen: CloudVoiceConfig) -> CloudVoiceConfig? {
        switch (self, frozen) {
        case (.azure(let current), .azure(var voice)):
            voice.host = current.host
            voice.region = current.region
            voice.userAgent = current.userAgent
            return .azure(voice)
        case (.openAICompatible(let current), .openAICompatible(var voice)):
            voice.baseURL = current.baseURL
            voice.usesKey = current.usesKey
            voice.responseTimeoutSeconds = current.responseTimeoutSeconds
            voice.voiceChoices = current.voiceChoices
            voice.maxRequestsAtOnce = current.maxRequestsAtOnce
            return .openAICompatible(voice)
        default:
            return nil
        }
    }

    /// Whether audio of `fingerprint` is made at its speed by the server
    /// (`VoiceFingerprint.isFixedSpeed`). For the meters' pace, which has the fingerprint
    /// alone.
    public static func takesSpeed(_ fingerprint: VoiceFingerprint) -> Bool {
        !fingerprint.isFixedSpeed
    }

    /// The speeds a voice of the service family `family` (`VoiceFingerprint.serviceFamily`)
    /// makes: Azure's prosody rate (`AzureVoiceConfig.prosodyRateRange`, 0.5–2), the OpenAI
    /// API's `speed` (`OpenAICompatibleVoiceConfig.speedRange`, 0.25–4). Any other family
    /// (the on-device voices, a provider added later) gets 0.5–2 on purpose, the range every
    /// voice that changes speed makes, until its own is written here. The one place the
    /// rule lives: `speedRange` and `PlaybackRate.range(of:)` both ask it.
    public static func speedRange(ofFamily family: String) -> ClosedRange<Double> {
        switch family {
        case "azure": AzureVoiceConfig.prosodyRateRange
        case OpenAICompatibleVoiceConfig.serviceFamily: OpenAICompatibleVoiceConfig.speedRange
        default: 0.5...2.0
        }
    }
}

/// A download's frozen settings are stored as JSON (`StoredDownloadVoice.synthesis`). An
/// Azure voice is written as the `AzureVoiceConfig` it always was, so the rows of earlier
/// builds read back and earlier builds read Azure rows of this one; another provider is
/// written under its own member ("openAICompatible").
extension CloudVoiceConfig: Codable {
    private enum CodingKeys: String, CodingKey {
        case openAICompatible
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let config = try container.decodeIfPresent(OpenAICompatibleVoiceConfig.self, forKey: .openAICompatible) {
            self = .openAICompatible(config)
        } else {
            self = .azure(try AzureVoiceConfig(from: decoder))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .azure(let config):
            try config.encode(to: encoder)
        case .openAICompatible(let config):
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(config, forKey: .openAICompatible)
        }
    }
}
