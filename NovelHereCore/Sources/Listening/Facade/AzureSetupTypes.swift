import AudioCodec
import AzureTTS
import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningScheduler
import Storage
import TTSConfig
import TTSControl

// The public types of the Azure setup and the voice editor (design-2 §7, §8), which
// `NovelHereServices+AzureSetup` takes and returns.

/// The region of the setup's page 1 (design-2 §7.2): a row of the table, or "Other
/// Region…" with a typed id (global cloud only).
public enum AzureRegionChoice: Sendable, Hashable {
    case listed(AzureRegion)
    case other(id: String)

    /// The region id: "eastasia", or the typed id trimmed.
    public var id: String {
        switch self {
        case .listed(let region): region.id
        case .other(let id): id.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// The speech host; nil for a typed id that is not lowercase letters and digits.
    public var host: String? {
        switch self {
        case .listed(let region): region.host
        case .other(let id): AzureRegion.otherRegionHost(id)
        }
    }

    var isOther: Bool {
        if case .other = self { true } else { false }
    }
}

/// Which key a one-off call uses: one typed in the setup and not saved yet, or a saved
/// config's (read from the Keychain by reference at send time, never into a view model).
/// Prints redacted.
public enum CloudCallKey: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    case unsaved(String)
    case config(id: String)

    var isUnsaved: Bool {
        if case .unsaved = self { true } else { false }
    }

    public var description: String {
        switch self {
        case .unsaved: "CloudCallKey.unsaved(<redacted>)"
        case .config(let id): "CloudCallKey.config(\(id))"
        }
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["key": description], displayStyle: .enum)
    }

    /// A key a request header can carry: visible ASCII only (an Azure key is 32 or 84
    /// letters and digits). Anything else is "This key has characters a key can't have."
    static func canBeAHeader(_ key: String) -> Bool {
        !key.isEmpty && key.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) }
    }
}

/// A region's voices as fetched (design-2 §7.4 "Cache"): the picker's list, kept in
/// `Application Support/VoiceLists/<host>.json` (public data, no key).
public struct AzureVoiceCatalog: Sendable, Equatable, Codable {
    public var host: String
    public var fetchedAt: Date
    public var voices: [AzureVoiceInfo]

    public init(host: String, fetchedAt: Date, voices: [AzureVoiceInfo]) {
        self.host = host
        self.fetchedAt = fetchedAt
        self.voices = voices
    }

    /// The voice the setup starts with (`AzureVoiceInfo.defaultVoice`).
    public var defaultVoice: AzureVoiceInfo? { AzureVoiceInfo.defaultVoice(in: voices) }

    public func voice(named shortName: String) -> AzureVoiceInfo? {
        voices.first { $0.shortName == shortName }
    }

    static func read(from file: URL) -> AzureVoiceCatalog? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(AzureVoiceCatalog.self, from: data)
    }

    /// Replaces the cached file; a write that fails leaves the previous one.
    func write(to file: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(self) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}

/// Play Sample's request (design-2 §7.5): the draft voice settings, the sample text and the
/// key. The facade sends it at the request's `speed` (the draft's own; 1× for a Fixed Speed
/// voice).
public struct SampleRequest: Sendable, Equatable {
    /// The voice of either provider (decision 96).
    public var config: CloudVoiceConfig
    public var text: String
    /// The key: typed in the setup or a saved config's. For an OpenAI-compatible voice
    /// that uses no key, `.unsaved("")` or the config's.
    public var key: CloudCallKey
    /// The speed the sample is spoken at (requests-6 decision 49): the voice editor's draft
    /// speed; 1× in the setup, where a new voice starts at 1×.
    public var speed: Double

    public init(config: CloudVoiceConfig, text: String, key: CloudCallKey, speed: Double = PlaybackRate.normal) {
        self.config = config
        self.text = text
        self.key = key
        self.speed = PlaybackRate.normalized(speed)
    }

    /// A sample of an Azure voice.
    public init(config: AzureVoiceConfig, text: String, key: CloudCallKey, speed: Double = PlaybackRate.normal) {
        self.init(config: .azure(config), text: text, key: key, speed: speed)
    }

    /// A sample of an OpenAI-compatible server's voice.
    public init(
        config: OpenAICompatibleVoiceConfig, text: String, key: CloudCallKey, speed: Double = PlaybackRate.normal
    ) {
        self.init(config: .openAICompatible(config), text: text, key: key, speed: speed)
    }

    /// The sample text for a voice whose language isn't known (an OpenAI-compatible
    /// server's): the app's language, Chinese or English.
    public static func text(forLanguage language: String) -> String {
        sampleTexts[language.lowercased().hasPrefix("zh") ? "zh" : "en"] ?? sampleTexts["en"] ?? ""
    }

    /// The fixed sample in the voice's language (design-2 §7.5): zh, en, ja, ko, fr, de
    /// and es, and the English one for any other multilingual voice; nil (no sample) for
    /// other monolingual voices.
    public static func text(for voice: AzureVoiceInfo) -> String? {
        let language = voice.locale.split(separator: "-").first.map { $0.lowercased() } ?? ""
        if let text = sampleTexts[language] { return text }
        return voice.isMultilingual ? sampleTexts["en"] : nil
    }

    static let sampleTexts: [String: String] = [
        "zh": "你好，我会用这个声音为你朗读。",
        "en": "Hello, I'll read your books in this voice.",
        "ja": "こんにちは。この声で本を読み上げます。",
        "ko": "안녕하세요. 이 목소리로 책을 읽어 드릴게요.",
        "fr": "Bonjour, je lirai vos livres avec cette voix.",
        "de": "Hallo, ich lese deine Bücher mit dieser Stimme vor.",
        "es": "Hola, leeré tus libros con esta voz.",
    ]
}

/// A decoded sample: canonical PCM (`CanonicalAudio`, 24 kHz mono), ready for the app's
/// `SamplePlayer`.
public struct SampleAudio: Sendable, Equatable {
    public var samples: [Float]
    /// What the request billed (`BillableCounter`).
    public var countedCharacters: Int

    public init(samples: [Float], countedCharacters: Int) {
        self.samples = samples
        self.countedCharacters = countedCharacters
    }

    public var duration: TimeInterval { CanonicalAudio.seconds(forSamples: samples.count) }
}

/// Page 3's Add (design-2 §7.7). Prints redacted.
public struct AzureVoiceSetup: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var name: String
    /// The key as typed (trimmed on use); it reaches only the Keychain.
    public var key: String
    /// The voice and options of page 2, with the region's host. Its `maxRequestCharacters`
    /// is replaced by `laterRequestSize`, and a speed in it is dropped.
    public var config: AzureVoiceConfig
    public var firstRequestSize: Int
    public var laterRequestSize: Int
    public var tier: ConfigTier

    public init(
        name: String, key: String, config: AzureVoiceConfig,
        firstRequestSize: Int = FirstRequestSize.defaultCharacters,
        laterRequestSize: Int = RequestSize.defaultCharacters, tier: ConfigTier = .unknown
    ) {
        self.name = name
        self.key = key
        self.config = config
        self.firstRequestSize = firstRequestSize
        self.laterRequestSize = laterRequestSize
        self.tier = tier
    }

    public var description: String { "AzureVoiceSetup(name: \(name), voice: \(config.voice), key: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["setup": description], displayStyle: .struct) }
}

/// One change of a saved voice's settings (design-2 §8.2). The sizes, tier and on switch
/// are columns: `AzureVoiceChanges` carries them with the edits.
public enum AzureVoiceEdit: Sendable, Equatable {
    /// Written to the `name` column and `_TTSName`.
    case name(String)
    /// Another voice of the region (`voiceChoices` gets its name and `display`). Options the
    /// new voice lacks are reset: style, style strength, role, speaking language, and the
    /// pitch for a Fixed Speed voice.
    case voice(AzureVoiceInfo, display: String)
    /// −50…+50 percent, 0 = the voice's own (no markup).
    case pitch(percent: Int)
    /// A style of the voice's `StyleList`; nil = No Style (the strength goes too).
    case style(String?)
    /// 0.1…2.0; nil = the default (1).
    case styleDegree(Double?)
    /// A role of the voice's `RolePlayList`; nil = No Role.
    case role(String?)
    /// A locale of the voice's speaking languages; nil = Automatic.
    case speakingLanguage(String?)
    /// An `X-Microsoft-OutputFormat` (Data Saver, Standard, High).
    case outputFormat(String)
}

extension AzureVoiceEdit {
    var isVoice: Bool {
        if case .voice = self { true } else { false }
    }
}

/// The voice editor's confirmed draft (decision 46), saved by `saveAzureVoice` in one write:
/// the edits in order (the voice first, so the options set after it are what stays), and
/// the columns that changed (nil keeps a column as stored).
public struct AzureVoiceChanges: Sendable, Equatable {
    public var edits: [AzureVoiceEdit]
    /// "Later Requests", clamped to `RequestSize.range`.
    public var requestSize: Int?
    /// "First Request", clamped to `FirstRequestSize.range`.
    public var firstRequestSize: Int?
    public var tier: ConfigTier?
    /// Use This Voice.
    public var isEnabled: Bool?
    /// The voice's own speed (requests-6 decision 49), `PlaybackRate.range`.
    public var speed: Double?
    /// The day the usage month starts (1...28, UTC; owner question 24), for every voice on
    /// the key.
    public var usageResetDay: Int?

    public init(
        edits: [AzureVoiceEdit] = [], requestSize: Int? = nil, firstRequestSize: Int? = nil, tier: ConfigTier? = nil,
        isEnabled: Bool? = nil, speed: Double? = nil, usageResetDay: Int? = nil
    ) {
        self.edits = edits
        self.requestSize = requestSize
        self.firstRequestSize = firstRequestSize
        self.tier = tier
        self.isEnabled = isEnabled
        self.speed = speed
        self.usageResetDay = usageResetDay
    }

    /// Nothing differs from the saved voice.
    public var isEmpty: Bool {
        edits.isEmpty && requestSize == nil && firstRequestSize == nil && tier == nil && isEnabled == nil && speed == nil
            && usageResetDay == nil
    }
}

/// What a saved change did.
public struct AzureVoiceEditResult: Sendable, Equatable {
    /// Options the new voice lacks were reset ("Some options were reset for this voice.").
    public var optionsReset: Bool
    /// The change made a new fingerprint: new audio for what is heard next.
    public var affectsAudio: Bool
    /// The voice whose stored audio (every speed of it) no config uses any more, for the
    /// earlier-audio row (design-2 §8.4: `audioSize(ofVoices:)`, `discardAudio(ofVoices:)`);
    /// nil when another config still uses it or the voice did not change.
    public var earlierVoice: VoiceFingerprint?

    public init(optionsReset: Bool = false, affectsAudio: Bool = false, earlierVoice: VoiceFingerprint? = nil) {
        self.optionsReset = optionsReset
        self.affectsAudio = affectsAudio
        self.earlierVoice = earlierVoice
    }
}
