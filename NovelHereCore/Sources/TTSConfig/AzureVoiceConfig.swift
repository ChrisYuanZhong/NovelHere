import CoreModel
import Foundation

/// Everything needed to ask Azure neural TTS for audio, except the subscription key
/// (which lives in the Keychain and is passed separately).
public struct AzureVoiceConfig: Codable, Sendable, Equatable {
    public struct VoiceChoice: Codable, Sendable, Equatable {
        public var name: String
        public var display: String

        public init(name: String, display: String? = nil) {
            self.name = name
            self.display = display ?? name
        }
    }

    /// PLAN 5.3: the two limits stored with each voice. Nothing edits them for an Azure
    /// voice, which keeps the defaults (only an OpenAI-compatible voice's can be edited,
    /// §5.7). The allowance is display-only.
    public struct Limits: Codable, Sendable, Equatable {
        public var requestsPerMinute: Int
        public var monthlyAllowance: Int

        public init(
            requestsPerMinute: Int = ProviderLimitDefaults.requestsPerMinute,
            monthlyAllowance: Int = ProviderLimitDefaults.monthlyAllowance
        ) {
            self.requestsPerMinute = requestsPerMinute
            self.monthlyAllowance = monthlyAllowance
        }
    }

    public static let defaultOutputFormat = "audio-24khz-48kbitrate-mono-mp3"
    public static let defaultMaxRequestCharacters = RequestSize.defaultCharacters
    /// The speeds `<prosody rate>` takes: Microsoft documents the multiplier "within 0.5 to
    /// 2 times" the voice's own rate.
    public static let prosodyRateRange = 0.5...2.0

    /// `{region}.tts.speech.microsoft.com` or `{region}.tts.speech.azure.cn`, lowercased.
    public var host: String
    public var region: String
    public var voice: String
    /// From the config's `voiceList`; empty when it had none.
    public var voiceChoices: [VoiceChoice]
    /// `xml:lang` of the request; nil means "derive from the voice name".
    public var language: String?
    public var style: String?
    public var styleDegree: String?
    public var role: String?
    /// The language a multilingual voice always speaks (`<lang xml:lang>`, design-2 §7.6);
    /// nil means the voice detects it ("Automatic"). Bills 30 characters per request.
    public var speakingLanguage: String?
    public var pitch: String?
    /// Speaking rate baked into the audio by the server (`<prosody rate>`, the multiplier
    /// form "1.35"). Set from the config's own speed (`atSpeed`, decision 49) for every
    /// config whose voice `supportsProsody`; a rate in an imported template is replaced by
    /// it.
    public var serverRate: String?
    public var outputFormat: String
    public var userAgent: String?
    public var maxRequestCharacters: Int
    /// The format's own speed slider (`ratePercent`, 0...1, 0.5 = normal) as a stored row
    /// has it; written back with the row and applied nowhere (`StoredConfigReader`).
    public var legacyRatePercent: Double?
    public var limits: Limits

    /// `host` defaults to the global cloud's host for `region`. Optional texts are trimmed and
    /// empty ones dropped; `maxRequestCharacters` is clamped to `RequestSize.range` (50...2,000).
    public init(
        host: String? = nil,
        region: String,
        voice: String,
        voiceChoices: [VoiceChoice] = [],
        language: String? = nil,
        style: String? = nil,
        styleDegree: String? = nil,
        role: String? = nil,
        speakingLanguage: String? = nil,
        pitch: String? = nil,
        serverRate: String? = nil,
        outputFormat: String = AzureVoiceConfig.defaultOutputFormat,
        userAgent: String? = nil,
        maxRequestCharacters: Int = AzureVoiceConfig.defaultMaxRequestCharacters,
        legacyRatePercent: Double? = nil,
        limits: Limits = Limits()
    ) {
        let region = region.trimmed.lowercased()
        self.host = host?.trimmed.lowercased().nonEmpty ?? Self.host(forRegion: region)
        self.region = region
        self.voice = voice.trimmed
        self.voiceChoices = voiceChoices
        self.language = language?.trimmed.nonEmpty
        self.style = style?.trimmed.nonEmpty
        self.styleDegree = styleDegree?.trimmed.nonEmpty
        self.role = role?.trimmed.nonEmpty
        self.speakingLanguage = speakingLanguage?.trimmed.nonEmpty
        self.pitch = pitch?.trimmed.nonEmpty
        self.serverRate = serverRate?.trimmed.nonEmpty
        self.outputFormat = outputFormat.trimmed.nonEmpty ?? Self.defaultOutputFormat
        self.userAgent = userAgent?.trimmed.nonEmpty
        self.maxRequestCharacters = Self.clampedRequestCharacters(maxRequestCharacters)
        self.legacyRatePercent = legacyRatePercent
        self.limits = limits
    }

    /// Tags stored audio (PLAN 5.5): family, voice, style, pitch, format and server rate.
    /// Never the key, region or host. Style degree, role and the speaking language change
    /// the audio too, so they are folded into the style field, in that order ("cheerful|
    /// degree=2|role=Girl|lang=zh-CN"; "lang=zh-CN" alone): `VoiceFingerprint` gains no
    /// field, and its six stored columns keep everything (design-2 §1.3). Exactly what
    /// `SSMLBuilder` sends: a Fixed Speed voice gets no pitch and no rate.
    public var fingerprint: VoiceFingerprint {
        var styleParts: [String] = []
        if let style { styleParts.append(style) }
        if style != nil, let styleDegree { styleParts.append("degree=\(styleDegree)") }
        if let role { styleParts.append("role=\(role)") }
        if let speakingLanguage { styleParts.append("lang=\(speakingLanguage)") }
        let prosody = supportsProsody
        return VoiceFingerprint(
            serviceFamily: "azure",
            voice: voice,
            style: styleParts.isEmpty ? nil : styleParts.joined(separator: "|"),
            pitch: prosody ? pitch : nil,
            outputFormat: outputFormat,
            serverRate: prosody ? serverRate : nil
        )
    }

    /// design-2 §1.1: false for a **Fixed Speed** voice, which gets no `<prosody>` (rate or
    /// pitch) and speaks at 1×. Pure: the rule is a `:` in the voice name (every MAI and
    /// Dragon voice: "zh-CN-Xiaoxiao:DragonHDLatestNeural"), the same rule as
    /// `AzureVoiceInfo.isFixedSpeed`, so it reads no voice list.
    public var supportsProsody: Bool { Self.supportsProsody(voice: voice) }

    public static func supportsProsody(voice: String) -> Bool { !voice.contains(":") }

    /// `xml:lang` to send: the configured one, else the locale prefix of the voice name
    /// ("zh-CN-XiaoxiaoNeural" -> "zh-CN"), else "en-US".
    public var effectiveLanguage: String {
        language ?? Self.language(fromVoice: voice) ?? "en-US"
    }

    // MARK: Hosts

    public static func host(forRegion region: String, chinaCloud: Bool = false) -> String {
        "\(region.trimmed.lowercased()).tts.speech." + (chinaCloud ? "azure.cn" : "microsoft.com")
    }

    /// The region if `host` is an Azure speech-synthesis host, else nil.
    public static func region(fromHost host: String) -> String? {
        let host = host.lowercased()
        for suffix in [".tts.speech.microsoft.com", ".tts.speech.azure.cn"] where host.hasSuffix(suffix) {
            let region = host.dropLast(suffix.count)
            let valid = !region.isEmpty && region.first != "-" && region.unicodeScalars.allSatisfy {
                ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-"
            }
            return valid ? String(region) : nil
        }
        return nil
    }

    /// The locale prefix of an Azure voice name: the part before any ":" without its last
    /// "-" piece ("zh-CN-XiaoxiaoNeural" -> "zh-CN", "zh-CN-shaanxi-XiaoniNeural" ->
    /// "zh-CN-shaanxi"). A Dragon or MAI voice's model name follows the ":" and may hold
    /// "-" of its own ("zh-CN-Bo:MAI-Voice-2-Flash" -> "zh-CN").
    public static func language(fromVoice voice: String) -> String? {
        let name = voice.prefix { $0 != ":" }
        let parts = name.split(separator: "-")
        guard parts.count >= 3 else { return nil }
        return parts.dropLast().joined(separator: "-")
    }

    public static func clampedRequestCharacters(_ value: Int) -> Int {
        RequestSize.clamped(value)
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nonEmpty: String? { isEmpty ? nil : self }
}
