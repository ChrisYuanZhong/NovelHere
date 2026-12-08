import Foundation

/// One voice of a region's voice list (`GET /cognitiveservices/voices/list`, design-2 §7.4),
/// as the voice picker and the Advanced options read it. Pure: decoding only.
///
/// Codable in its own shape (camelCase keys), for the app's cache of the list; the service's
/// JSON is read with `decodeList`.
public struct AzureVoiceInfo: Sendable, Hashable, Codable, Identifiable {
    public enum Gender: String, Sendable, Hashable, Codable, CaseIterable {
        case female, male, neutral
    }

    /// "zh-CN-XiaoxiaoMultilingualNeural": what a request names (`AzureVoiceConfig.voice`).
    public var shortName: String
    /// "Xiaoxiao Multilingual".
    public var displayName: String?
    /// "晓晓 多语言": the name in the voice's own language.
    public var localName: String?
    public var gender: Gender?
    /// "zh-CN".
    public var locale: String
    /// "Chinese (Mandarin, Simplified)".
    public var localeName: String?
    /// The speaking styles (`mstts:express-as style`).
    public var styles: [String]
    /// The roles (`mstts:express-as role`).
    public var roles: [String]
    /// The other languages a multilingual voice speaks (`<lang xml:lang>`).
    public var secondaryLocales: [String]
    /// "Neural", "NeuralHD".
    public var voiceType: String?
    /// "GA" or "Preview" (deprecated voices are dropped by `decodeList`).
    public var status: String?
    public var sampleRateHertz: Int?
    /// `VoiceTag.ModelSeries`: "Multilingual", "Monolingual", "MAI-Voice-2.1", ...
    public var modelSeries: [String]

    public init(
        shortName: String, displayName: String? = nil, localName: String? = nil, gender: Gender? = nil,
        locale: String, localeName: String? = nil, styles: [String] = [], roles: [String] = [],
        secondaryLocales: [String] = [], voiceType: String? = nil, status: String? = nil,
        sampleRateHertz: Int? = nil, modelSeries: [String] = []
    ) {
        self.shortName = shortName
        self.displayName = displayName
        self.localName = localName
        self.gender = gender
        self.locale = locale
        self.localeName = localeName
        self.styles = styles
        self.roles = roles
        self.secondaryLocales = secondaryLocales
        self.voiceType = voiceType
        self.status = status
        self.sampleRateHertz = sampleRateHertz
        self.modelSeries = modelSeries
    }

    public var id: String { shortName }

    /// design-2 §1.1: a Fixed Speed voice (MAI, Dragon) speaks at 1× and takes no pitch.
    /// The rule is a `:` in the name, the same as `AzureVoiceConfig.supportsProsody`.
    public var isFixedSpeed: Bool { !AzureVoiceConfig.supportsProsody(voice: shortName) }

    /// The list calls it an HD voice (`VoiceType` "NeuralHD"). Every such voice in the saved
    /// list also has a `:`; one without would be offered a speed and a pitch it does not take
    /// (`isUnexpectedHD`). Only tests read these two yet: nothing logs such a voice.
    public var isFixedSpeedByType: Bool { voiceType?.caseInsensitiveCompare("NeuralHD") == .orderedSame }

    /// An HD voice the `:` rule does not catch.
    public var isUnexpectedHD: Bool { isFixedSpeedByType && !isFixedSpeed }

    /// Speaks other languages: `ModelSeries` "Multilingual", or secondary locales.
    public var isMultilingual: Bool {
        modelSeries.contains { $0.caseInsensitiveCompare("Multilingual") == .orderedSame } || !secondaryLocales.isEmpty
    }

    public var isPreview: Bool { status?.caseInsensitiveCompare("Preview") == .orderedSame }

    /// Generally available (not a preview).
    public var isGA: Bool { status?.caseInsensitiveCompare("GA") == .orderedSame }

    /// The choices of the Speaking Language option: the voice's own locale first, then its
    /// secondary locales in the list's order, each once.
    public var speakingLanguages: [String] {
        var seen: Set<String> = []
        return ([locale] + secondaryLocales).filter { seen.insert($0.lowercased()).inserted }
    }

    /// The name to show: the local name in its own language when the app's language is
    /// the voice's ("晓晓 多语言" in zh-Hans), else the display name.
    public func name(forAppLanguage language: String?) -> String {
        let voiceLanguage = locale.split(separator: "-").first.map { String($0).lowercased() }
        let appLanguage = language?.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { String($0).lowercased() }
        if let localName, !localName.isEmpty, voiceLanguage != nil, voiceLanguage == appLanguage { return localName }
        return displayName ?? localName ?? shortName
    }

    // MARK: Decoding the service's list

    public enum DecodeError: Error, Equatable, Sendable {
        /// Not JSON, or not an array at the top.
        case notAVoiceList
    }

    /// The voices of the service's JSON, in its order. Tolerant, as the service may change:
    /// numbers are read from strings or numbers, every field but `ShortName` and `Locale`
    /// may be missing, an entry without those two is skipped, unknown keys are ignored.
    /// Deprecated voices are dropped. Throws only when the whole is not a JSON array.
    public static func decodeList(_ data: Data) throws(DecodeError) -> [AzureVoiceInfo] {
        guard let json = try? JSONValue.parse(data), let entries = json.arrayValue else { throw .notAVoiceList }
        return entries.compactMap(voice(from:))
    }

    static func voice(from entry: JSONValue) -> AzureVoiceInfo? {
        guard let shortName = entry["ShortName"]?.looseString?.trimmed.nonEmpty,
              let locale = entry["Locale"]?.looseString?.trimmed.nonEmpty else { return nil }
        let status = entry["Status"]?.looseString?.trimmed.nonEmpty
        if status?.caseInsensitiveCompare("Deprecated") == .orderedSame { return nil }
        return AzureVoiceInfo(
            shortName: shortName,
            displayName: entry["DisplayName"]?.looseString?.trimmed.nonEmpty,
            localName: entry["LocalName"]?.looseString?.trimmed.nonEmpty,
            gender: entry["Gender"]?.looseString.flatMap { Gender(rawValue: $0.trimmed.lowercased()) },
            locale: locale,
            localeName: entry["LocaleName"]?.looseString?.trimmed.nonEmpty,
            styles: strings(entry["StyleList"]),
            roles: strings(entry["RolePlayList"]),
            secondaryLocales: strings(entry["SecondaryLocaleList"]),
            voiceType: entry["VoiceType"]?.looseString?.trimmed.nonEmpty,
            status: status,
            sampleRateHertz: entry["SampleRateHertz"]?.looseInt,
            modelSeries: strings(entry["VoiceTag"]?["ModelSeries"]))
    }

    /// An array of scalars as texts; a lone scalar as one text.
    private static func strings(_ value: JSONValue?) -> [String] {
        guard let value else { return [] }
        if let items = value.arrayValue { return items.compactMap { $0.looseString?.trimmed.nonEmpty } }
        return value.looseString?.trimmed.nonEmpty.map { [$0] } ?? []
    }

    // MARK: The default voice

    /// The voice the setup starts with (design-2 §7.5).
    public static let preferredDefault = "zh-CN-XiaoxiaoMultilingualNeural"

    /// `zh-CN-XiaoxiaoMultilingualNeural` if the region lists it; else
    /// `zh-CN-XiaoxiaoNeural`; else the first generally available zh-CN voice that is not
    /// Fixed Speed; else the first voice that is not Fixed Speed. Never a Fixed Speed voice;
    /// nil when there is none.
    public static func defaultVoice(in voices: [AzureVoiceInfo]) -> AzureVoiceInfo? {
        let usable = voices.filter { !$0.isFixedSpeed }
        for name in [preferredDefault, "zh-CN-XiaoxiaoNeural"] {
            if let voice = usable.first(where: { $0.shortName == name }) { return voice }
        }
        return usable.first { $0.locale.caseInsensitiveCompare("zh-CN") == .orderedSame && $0.isGA }
            ?? usable.first
    }
}
