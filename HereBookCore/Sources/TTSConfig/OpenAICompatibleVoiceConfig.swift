import CoreModel
import Foundation

/// Everything needed to ask an OpenAI-compatible speech server for audio (decision 96,
/// PLAN 5.7): `POST <baseURL>/audio/speech` with a JSON body of model, input, voice, speed
/// and `response_format`, and a bearer key when the server wants one (the key lives in the
/// Keychain and is passed separately).
///
/// Nothing in it is Azure's: no region, SSML, pricing tier or billing rule. The limits
/// (requests per minute, monthly allowance) and request sizes are the config row's columns,
/// set in the voice's Advanced page; they start at the numbers Azure uses.
public struct OpenAICompatibleVoiceConfig: Codable, Sendable, Equatable {
    /// One voice of the user's list: the name sent to the server, and the name shown.
    public struct VoiceChoice: Codable, Sendable, Equatable, Hashable {
        public var name: String
        public var display: String

        public init(name: String, display: String? = nil) {
            let name = name.trimmed
            self.name = name
            self.display = display?.trimmed.nonEmpty ?? name
        }
    }

    /// The service family of the fingerprint (`VoiceFingerprint.serviceFamily`).
    public static let serviceFamily = "openai-compatible"
    /// The only format HereBook decodes while it arrives.
    public static let responseFormat = "mp3"
    /// `fingerprint.outputFormat`: what is asked for, not a bit rate (the server picks it).
    public static let fingerprintFormat = "mp3"
    /// How long a request may go without a byte before it fails (`TextRequestTimeouts`).
    /// Many such servers make the whole answer before they send any of it, so the wait
    /// grows with the request; Azure streams and gets 10 s.
    /// 300 s: a local Qwen3-TTS makes about 2 characters of Chinese a second before it
    /// sends anything, so a 500-character request takes over 4 minutes.
    public static let defaultResponseTimeoutSeconds: TimeInterval = 300
    public static let responseTimeoutChoices: [TimeInterval] = [30, 60, 120, 180, 300, 600, 900]
    /// The API's own limits of `input` and `speed`.
    public static let maxInputCharacters = RequestSize.largestRange.upperBound
    public static let speedRange = 0.25...4.0
    /// "Later Requests" of such a voice: up to the API's `input` limit.
    public static let requestSizeRange = RequestSize.range.lowerBound...maxInputCharacters
    /// The later request size a new voice starts at: 500, not Azure's 1000. A server that
    /// makes the whole answer before it sends it makes the listener wait for all of it.
    public static let defaultRequestCharacters = 500
    /// "Requests at Once" a new voice starts at: one. Most servers one runs oneself make one
    /// answer at a time and queue the rest, where they time out.
    public static let defaultRequestsAtOnce = 1
    public static let requestsAtOnceRange = 1...8

    /// The API's base, normalized (`normalizedBaseURL`): scheme, host, port and the path up
    /// to `/audio/speech`, never ending in "/" ("http://192.168.1.10:8000/v1").
    public var baseURL: String
    public var model: String
    /// The name sent as `voice`.
    public var voice: String
    /// The user's voice list (decision 96): each name the server takes, with the name the
    /// app shows. The setup fills it from the server when it lists voices.
    public var voiceChoices: [VoiceChoice]
    /// The server wants a bearer key, stored in the Keychain. False for servers that take
    /// none (most local ones): no key is read or sent.
    public var usesKey: Bool
    /// The server honors `speed`: the speed is sent and made into the audio. False: the
    /// voice is a Fixed Speed voice (1×) and `speed` is never sent.
    public var sendsSpeed: Bool
    /// Members merged into every request body, for what a server takes beyond the API
    /// (Qwen's `language` and `instructions`, Kokoro's `lang_code`). They never replace
    /// `model`, `input`, `voice`, `speed` or `response_format`.
    public var extraFields: [String: JSONValue]
    public var responseTimeoutSeconds: TimeInterval
    /// The speed baked into the audio (`speed`, the multiplier form "1.35"), set by the
    /// roster from the voice's own speed; nil at 1× and when `sendsSpeed` is off.
    public var serverRate: String?
    /// The later request size a row falls back to without the user's own.
    public var maxRequestCharacters: Int
    /// The most requests sent to the server at once (all of the server's voices together,
    /// `KeyTerms.maxRequestsAtOnce`); nil for no cap beyond the scheduler's own.
    public var maxRequestsAtOnce: Int?

    public init(
        baseURL: String,
        model: String,
        voice: String,
        voiceChoices: [VoiceChoice] = [],
        usesKey: Bool = false,
        sendsSpeed: Bool = true,
        extraFields: [String: JSONValue] = [:],
        responseTimeoutSeconds: TimeInterval = OpenAICompatibleVoiceConfig.defaultResponseTimeoutSeconds,
        serverRate: String? = nil,
        maxRequestCharacters: Int = OpenAICompatibleVoiceConfig.defaultRequestCharacters,
        maxRequestsAtOnce: Int? = OpenAICompatibleVoiceConfig.defaultRequestsAtOnce
    ) {
        self.baseURL = Self.normalizedBaseURL(baseURL) ?? baseURL.trimmed
        self.model = model.trimmed
        self.voice = voice.trimmed
        var seen: Set<String> = []
        self.voiceChoices = voiceChoices.filter { !$0.name.isEmpty && seen.insert($0.name).inserted }
        self.usesKey = usesKey
        self.sendsSpeed = sendsSpeed
        self.extraFields = extraFields.filter { !Self.fixedFields.contains($0.key) }
        self.responseTimeoutSeconds = Self.clampedTimeout(responseTimeoutSeconds)
        self.serverRate = sendsSpeed ? serverRate?.trimmed.nonEmpty : nil
        self.maxRequestCharacters = RequestSize.clamped(maxRequestCharacters, to: Self.requestSizeRange)
        self.maxRequestsAtOnce = maxRequestsAtOnce.map {
            min(max($0, Self.requestsAtOnceRange.lowerBound), Self.requestsAtOnceRange.upperBound)
        }
    }

    // MARK: Identity

    /// The connection's identity (`HostKey`): scheme, host and port, lowercased
    /// ("http://192.168.1.10:8000"). Sessions, checks, link memory and the gate's state are
    /// kept by it; it can never equal an Azure host, which has no scheme.
    public var host: String { Self.origin(ofBaseURL: baseURL) ?? baseURL.lowercased() }

    /// Tags stored audio (PLAN 5.5). Unlike Azure's, it names the server: an OpenAI-
    /// compatible server is the voice engine, so the same model and voice names on two
    /// servers are two voices. `voice` is the voice's name; `style` holds the model, the
    /// server and the extra fields (which can change the audio), in that order, and
    /// `VoiceFingerprint.fixedSpeedMarker` when the server doesn't take `speed` (so the
    /// coordinator, which sees fingerprints only, knows a Fixed Speed voice); the format is
    /// "mp3"; the rate is the speed sent. Never the key.
    public var fingerprint: VoiceFingerprint {
        var style = "model=\(model)|server=\(Self.serverName(ofBaseURL: baseURL))"
        if !sendsSpeed { style += "|" + VoiceFingerprint.fixedSpeedMarker }
        if !extraFields.isEmpty {
            style += "|extra=" + String(decoding: JSONValue.object(extraFields).serialized(), as: UTF8.self)
        }
        return VoiceFingerprint(
            serviceFamily: Self.serviceFamily, voice: voice, style: style, outputFormat: Self.fingerprintFormat,
            serverRate: sendsSpeed ? serverRate : nil)
    }

    /// The name of `voice` in the user's list; the name itself when it isn't listed.
    public var voiceDisplayName: String {
        voiceChoices.first { $0.name == voice }?.display ?? voice
    }

    // MARK: Requests

    /// The members a request body always has, which `extraFields` can't replace.
    public static let fixedFields: Set<String> = ["model", "input", "voice", "speed", "response_format"]

    public var speechURL: URL? { URL(string: baseURL + "/audio/speech") }
    public var modelsURL: URL? { URL(string: baseURL + "/models") }
    /// Kokoro-FastAPI and others list their voices here; the API itself has no voice list.
    public var voicesURL: URL? { URL(string: baseURL + "/audio/voices") }

    /// The request body for `text`: the extra fields, then the fixed members over them.
    public func body(for text: String) -> JSONValue {
        var members = extraFields
        members["model"] = .string(model)
        members["input"] = .string(text)
        members["voice"] = .string(voice)
        members["response_format"] = .string(Self.responseFormat)
        if sendsSpeed, let rate = serverRate.flatMap(Double.init), rate.isFinite, rate > 0 {
            members["speed"] = .double(min(max(rate, Self.speedRange.lowerBound), Self.speedRange.upperBound))
        }
        return .object(members)
    }

    /// What a request of `text` counts toward the usage meter: its characters as sent. No
    /// markup and no double-counted characters: those are Azure's rules.
    public static func countedCharacters(_ text: String) -> Int {
        text.unicodeScalars.count
    }

    // MARK: Addresses

    /// The base URL of an address as typed: a scheme added when there is none (https), a
    /// trailing "/audio/speech" or "/" taken off, and "/v1" when no path is left
    /// ("http://host:8000" → "http://host:8000/v1"; "http://host:8000/v1/audio/speech" →
    /// "http://host:8000/v1"). Nil for anything else than an http or https address with a
    /// host and no user name, password, query or fragment.
    public static func normalizedBaseURL(_ typed: String) -> String? {
        var text = typed.trimmed
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil
        else { return nil }
        if let port = components.port, !(1...65_535).contains(port) { return nil }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        for suffix in ["/audio/speech", "/audio"] where path.lowercased().hasSuffix(suffix) {
            path.removeLast(suffix.count)
            break
        }
        while path.hasSuffix("/") { path.removeLast() }
        if path.isEmpty { path = "/v1" }
        components.scheme = scheme
        components.host = host.lowercased()
        components.percentEncodedPath = path
        return components.string
    }

    /// "http://host:8000" of "http://host:8000/v1", lowercased.
    public static func origin(ofBaseURL baseURL: String) -> String? {
        guard let components = URLComponents(string: baseURL), let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty else { return nil }
        return "\(scheme)://\(host)" + (components.port.map { ":\($0)" } ?? "")
    }

    /// "host:8000/v1" of "http://host:8000/v1": the server as the fingerprint and the
    /// screens name it, without the scheme.
    public static func serverName(ofBaseURL baseURL: String) -> String {
        guard let components = URLComponents(string: baseURL), let host = components.host?.lowercased() else {
            return baseURL
        }
        return host + (components.port.map { ":\($0)" } ?? "") + components.percentEncodedPath
    }

    /// True when `host` (a `HostKey`'s text) is the origin of an OpenAI-compatible server,
    /// not an Azure host.
    public static func isOrigin(_ host: String) -> Bool {
        let lowered = host.lowercased()
        return lowered.hasPrefix("http://") || lowered.hasPrefix("https://")
    }

    /// The address sends the key unencrypted: http, not https.
    public var isUnencrypted: Bool { baseURL.lowercased().hasPrefix("http://") }

    // MARK: Values

    static func clampedTimeout(_ seconds: TimeInterval) -> TimeInterval {
        guard seconds.isFinite else { return defaultResponseTimeoutSeconds }
        return min(max(seconds, RetryDefaults.idleTimeoutSeconds), 3_600)
    }

    /// The usage and rate-limit identity of a server that takes no key (decision 96): what
    /// `ConfigSecrets.keyFingerprint` is for a keyed config, made from the server's origin
    /// instead, so the voices of one keyless server share one limiter and one meter. 16 hex
    /// digits, as a key's.
    public static func keylessFingerprint(baseURL: String) -> String {
        let origin = origin(ofBaseURL: baseURL) ?? baseURL.lowercased()
        return String(StableHash.sha256Hex("herebook.keyless-server.v1\n" + origin).prefix(16))
    }
}
