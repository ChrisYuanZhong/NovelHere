import Foundation
import Listening
import Storage
import TTSConfig

/// The words of the Azure setup and the voice editor (design-2 §7, §8): the failure
/// messages of design-2 §7.2's table, the names of regions, styles, roles and audio
/// qualities, and the default voice name. Region and geography names are catalog keys
/// (`AzureRegion.name`); styles and roles the service doesn't name here show as the
/// service's own id.
enum AzureSetupText {
    /// The app's language as the voice names follow it ("zh-Hans", "en"): the localization
    /// the bundle runs in, not the device's region.
    static var appLanguage: String { Bundle.main.preferredLocalizations.first ?? "en" }

    static var voiceLocale: String {
        let language = appLanguage
        guard Locale.Language(identifier: language).region == nil,
              let region = Locale.current.region else { return language }
        return language + "-" + region.identifier
    }

    // MARK: Regions

    /// "East Asia" (东亚): the region's name in the app's language; a typed region's id.
    static func regionName(_ choice: AzureRegionChoice) -> String {
        switch choice {
        case .listed(let region): regionName(region)
        case .other(let id): id.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    static func regionName(_ region: AzureRegion) -> String {
        String(localized: String.LocalizationValue(region.name))
    }

    /// The region of a saved voice's host: its name, or the id when the table doesn't have
    /// it.
    static func regionName(id: String) -> String {
        AzureRegion.region(id: id).map(regionName) ?? id
    }

    static func geographyName(_ geography: AzureRegion.Geography) -> String {
        String(localized: String.LocalizationValue(geography.name))
    }

    /// "East Asia · eastasia": the name and the id the Azure portal shows.
    static func regionNameAndID(id: String) -> String {
        guard let region = AzureRegion.region(id: id) else { return id }
        return joined(regionName(region), region.id)
    }

    /// Two details as one line: "%1$@ · %2$@", a catalog key so the separator can be
    /// localized.
    static func joined(_ first: String, _ second: String) -> String {
        String(localized: "\(first) · \(second)", comment: "Two details on one line: “Female · Multilingual”, “East Asia · eastasia”.")
    }

    static func joined(_ parts: [String]) -> String {
        guard var line = parts.first else { return "" }
        for part in parts.dropFirst() { line = joined(line, part) }
        return line
    }

    // MARK: Voices

    /// The voice's name as the app's language reads it: "晓晓 多语言" in zh-Hans,
    /// "Xiaoxiao Multilingual" otherwise.
    static func voiceName(_ voice: AzureVoiceInfo, appLanguage: String = appLanguage) -> String {
        voice.name(forAppLanguage: appLanguage)
    }

    /// A saved voice's name: from the region's list when it is known, else the name the
    /// config keeps beside the voice (`voiceChoices`), else the service's id.
    static func voiceName(of config: AzureVoiceConfig, catalog: AzureVoiceCatalog?) -> String {
        if let voice = catalog?.voice(named: config.voice) { return voiceName(voice) }
        if let display = config.voiceChoices.first(where: { $0.name == config.voice })?.display, !display.isEmpty {
            return display
        }
        return config.voice
    }

    /// Page 3's default name (design-2 §7.7): "Microsoft Azure 晓晓 多语言" in zh-Hans,
    /// "Microsoft Azure Xiaoxiao Multilingual" in English.
    static func defaultName(for voice: AzureVoiceInfo, appLanguage: String = appLanguage) -> String {
        let name = voiceName(voice, appLanguage: appLanguage)
        return String(localized: "Microsoft Azure \(name)", comment: "The default name of a new Azure voice: “Microsoft Azure” and the voice's name.")
    }

    static func gender(_ gender: AzureVoiceInfo.Gender) -> String {
        switch gender {
        case .female: String(localized: "Female", comment: "Voice picker: a female voice.")
        case .male: String(localized: "Male", comment: "Voice picker: a male voice.")
        case .neutral: String(localized: "Neutral", comment: "Voice picker: a voice that is neither female nor male.")
        }
    }

    /// The picker row's second line: gender, Multilingual, Preview.
    static func details(_ voice: AzureVoiceInfo) -> String {
        var parts: [String] = []
        if let value = voice.gender { parts.append(Self.gender(value)) }
        if voice.isMultilingual { parts.append(String(localized: "Multilingual")) }
        if voice.isPreview { parts.append(String(localized: "Preview", comment: "Voice picker: a voice the service marks as a preview.")) }
        return joined(parts)
    }

    /// A language or locale in the app's language: "Chinese (China)", "中文（中国）".
    static func languageName(_ identifier: String) -> String {
        Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }

    // MARK: Advanced options (design-2 §7.6)

    /// A speaking style by the service's id; an id not named here shows as itself.
    static func styleName(_ id: String) -> String {
        switch id.lowercased() {
        case "affectionate": String(localized: "Affectionate", comment: "Azure speaking style.")
        case "angry": String(localized: "Angry", comment: "Azure speaking style.")
        case "assistant": String(localized: "Assistant", comment: "Azure speaking style.")
        case "calm": String(localized: "Calm", comment: "Azure speaking style.")
        case "chat": String(localized: "Chat", comment: "Azure speaking style.")
        case "cheerful": String(localized: "Cheerful", comment: "Azure speaking style.")
        case "customerservice": String(localized: "Customer Service", comment: "Azure speaking style.")
        case "documentary-narration": String(localized: "Documentary Narration", comment: "Azure speaking style.")
        case "empathetic": String(localized: "Empathetic", comment: "Azure speaking style.")
        case "excited": String(localized: "Excited", comment: "Azure speaking style.")
        case "fearful": String(localized: "Fearful", comment: "Azure speaking style.")
        case "friendly": String(localized: "Friendly", comment: "Azure speaking style.")
        case "gentle": String(localized: "Gentle", comment: "Azure speaking style.")
        case "lyrical": String(localized: "Lyrical", comment: "Azure speaking style.")
        case "narration-professional": String(localized: "Professional Narration", comment: "Azure speaking style.")
        case "narration-relaxed": String(localized: "Relaxed Narration", comment: "Azure speaking style.")
        case "newscast": String(localized: "Newscast", comment: "Azure speaking style.")
        case "poetry-reading": String(localized: "Poetry Reading", comment: "Azure speaking style.")
        case "sad": String(localized: "Sad", comment: "Azure speaking style.")
        case "serious": String(localized: "Serious", comment: "Azure speaking style.")
        case "sorry": String(localized: "Sorry", comment: "Azure speaking style.")
        case "story": String(localized: "Storytelling", comment: "Azure speaking style.")
        case "whispering": String(localized: "Whispering", comment: "Azure speaking style.")
        default: id
        }
    }

    /// A role by the service's id; an id not named here shows as itself.
    static func roleName(_ id: String) -> String {
        switch id.lowercased() {
        case "girl": String(localized: "Girl", comment: "Azure voice role.")
        case "boy": String(localized: "Boy", comment: "Azure voice role.")
        case "youngadultfemale": String(localized: "Young Adult Female", comment: "Azure voice role.")
        case "youngadultmale": String(localized: "Young Adult Male", comment: "Azure voice role.")
        case "olderadultfemale": String(localized: "Older Adult Female", comment: "Azure voice role.")
        case "olderadultmale": String(localized: "Older Adult Male", comment: "Azure voice role.")
        case "seniorfemale": String(localized: "Senior Female", comment: "Azure voice role.")
        case "seniormale": String(localized: "Senior Male", comment: "Azure voice role.")
        case "narrator": String(localized: "Narrator", comment: "Azure voice role.")
        default: id
        }
    }

    /// The pitch as the slider shows it: "+10%", "0%", "−5%".
    static func pitch(_ percent: Int) -> String {
        let sign = percent > 0 ? "+" : (percent < 0 ? "−" : "")
        return sign + (Double(abs(percent)) / 100).formatted(.percent.precision(.fractionLength(0)))
    }

    /// Style strength: "1.5".
    static func styleDegree(_ degree: Double) -> String {
        degree.formatted(.number.precision(.fractionLength(1)))
    }

    // MARK: Failures

    /// design-2 §7.2's message for a one-off call that failed; nil for one with nothing to
    /// show (canceled) or one handled elsewhere (consent: the consent page is pushed).
    static func message(_ failure: CloudCallFailure) -> String? {
        switch failure {
        case .offline:
            String(localized: "No internet connection.")
        case .cannotReach:
            String(localized: "Couldn't reach Azure. Check your connection and try again.")
        case .noSuchRegion(let id):
            String(localized: "There's no Azure Speech region called “\(id)”.")
        case .blockedNetwork:
            String(localized: "This network blocks Azure or needs you to sign in.")
        case .keyRejected(let id):
            keyRejected(regionName: regionName(id: id))
        case .resourceRefused:
            String(localized: "Azure refused this resource. Check that it's enabled in the Azure portal.")
        case .busy:
            String(localized: "Azure is busy. Try again in a minute.")
        case .serverProblem:
            String(localized: "Azure had a problem. Try again later.")
        case .badRequest, .badAudio:
            String(localized: "Azure couldn't use this request.")
        case .noVoices:
            String(localized: "Azure sent no voices for this region.")
        case .invalidKey:
            String(localized: "This key has characters a key can't have.")
        case .missingKey:
            noKey
        case .keyUnavailable:
            String(localized: "The key can't be read until this iPhone is unlocked.")
        case .spendGuard:
            // DEBUG only (the live runs' spend guard): never in a Release build.
            "The test budget for Azure requests is used up."
        case .needsConsent:
            String(localized: "Server voices are off until you agree to send the book's text to the voices' servers.")
        case .canceled:
            nil
        case .invalidAddress, .notOpenAICompatible, .serverWantsKey, .serverKeyRejected, .serverRefused,
             .answeringAnotherRequest:
            // An OpenAI-compatible server's own (decision 96).
            OpenAICompatibleText.message(failure)
        }
    }

    /// 401: a wrong key and a key of another region look the same.
    private static func keyRejected(regionName: String) -> String {
        String(localized: "The key isn't accepted in \(regionName). Check the key, and that \(regionName) is the region on the resource's Keys and Endpoint page.")
    }

    /// A saved voice without its key (`ConfigSummary.warning`, `.missingKey`).
    static var noKey: String {
        String(localized: "No key. Remove this voice and add it again with its key.")
    }

    /// Why Add or an editor change failed.
    static func message(_ failure: ConfigSaveFailure) -> String {
        switch failure {
        case .notFound:
            String(localized: "This voice was removed.")
        case .notAzure:
            String(localized: "This voice can't be changed.")
        case .emptyName:
            String(localized: "Enter a name.")
        case .invalidKey:
            String(localized: "This key has characters a key can't have.")
        case .invalidPitch:
            String(localized: "This pitch can't be used.")
        case .voiceNotListed:
            String(localized: "This voice isn't in the region's voice list. Refresh the list and choose again.")
        case .secretStoreFailed:
            String(localized: "The key couldn't be saved in the Keychain. Try again.")
        case .secretUnreadable:
            String(localized: "The key couldn't be read from the Keychain, so nothing was saved. Try again, or remove this voice and add it again with its key.")
        case .storage(let error):
            error.message
        }
    }
}

/// Audio Quality (design-2 §7.6): the three formats offered, as `X-Microsoft-OutputFormat`.
enum AzureAudioQuality: String, CaseIterable, Identifiable {
    case dataSaver = "audio-16khz-32kbitrate-mono-mp3"
    case standard = "audio-24khz-48kbitrate-mono-mp3"
    case high = "audio-24khz-96kbitrate-mono-mp3"

    var id: String { rawValue }

    /// The quality of a stored format; nil for a format the setup doesn't offer (an
    /// imported one), which the picker shows as itself.
    init?(format: String) {
        self.init(rawValue: format.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    var name: String {
        switch self {
        case .dataSaver: String(localized: "Data Saver", comment: "Audio Quality: 16 kHz, 32 kbit/s.")
        case .standard: String(localized: "Standard", comment: "Audio Quality: 24 kHz, 48 kbit/s (the default).")
        case .high: String(localized: "High", comment: "Audio Quality: 24 kHz, 96 kbit/s.")
        }
    }

    /// About how much an hour of audio at 1× takes.
    var megabytesPerHour: Int {
        switch self {
        case .dataSaver: 14
        case .standard: 22
        case .high: 43
        }
    }

    var sizeText: String {
        String(localized: "About \(megabytesPerHour) MB per hour", comment: "Audio Quality: storage an hour of audio takes.")
    }
}
