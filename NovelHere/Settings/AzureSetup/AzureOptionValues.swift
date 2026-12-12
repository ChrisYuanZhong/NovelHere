import CoreModel
import Foundation
import Listening
import TTSConfig
import TTSControl

/// The voice options of design-2 §7.6 as the setup and the editor show them.
struct AzureOptionValues: Equatable {
    /// −50…+50, step 5; 0 is the voice's own (no markup).
    var pitchPercent = 0
    var style: String?
    /// 0.1…2.0, step 0.1; 1 is the default (no attribute).
    var styleDegree = 1.0
    var role: String?
    /// A locale of the voice's speaking languages; nil is Automatic.
    var speakingLanguage: String?
    var outputFormat = AzureVoiceConfig.defaultOutputFormat
    var firstRequestSize = FirstRequestSize.defaultCharacters
    var laterRequestSize = RequestSize.defaultCharacters
    var tier = ConfigTier.unknown

    static let pitchRange = AzurePitch.range
    static let pitchStep = 5
    static let styleDegreeRange = AzureStyleDegree.range
    static let styleDegreeStep = 0.1

    init() {}

    /// A saved voice's options.
    init(_ config: AzureVoiceConfig, summary: ConfigSummary) {
        pitchPercent = AzurePitch.percent(of: config.pitch) ?? 0
        style = config.style
        styleDegree = AzureStyleDegree.value(of: config.styleDegree) ?? 1
        role = config.role
        speakingLanguage = config.speakingLanguage
        outputFormat = config.outputFormat
        firstRequestSize = summary.firstRequestSize
        laterRequestSize = summary.requestSize
        tier = summary.tier
    }

    /// These options for `voice`: what it lacks is reset (style and strength, role,
    /// speaking language; the pitch for a Fixed Speed voice), as the editor does.
    func adapted(to voice: AzureVoiceInfo) -> (values: AzureOptionValues, wasReset: Bool) {
        var values = self
        var reset = false
        if let style, !voice.styles.contains(style) {
            values.style = nil
            values.styleDegree = 1
            reset = true
        }
        if let role, !voice.roles.contains(role) {
            values.role = nil
            reset = true
        }
        if let speakingLanguage,
           !voice.isMultilingual || !voice.speakingLanguages.contains(where: { $0.caseInsensitiveCompare(speakingLanguage) == .orderedSame }) {
            values.speakingLanguage = nil
            reset = true
        }
        if voice.isFixedSpeed, pitchPercent != 0 {
            values.pitchPercent = 0
            reset = true
        }
        return (values, reset)
    }

    /// The settings to save or sample.
    func config(host: String, region: String, voice: String, display: String) -> AzureVoiceConfig {
        AzureVoiceConfig(
            host: host, region: region, voice: voice,
            voiceChoices: [AzureVoiceConfig.VoiceChoice(name: voice, display: display)],
            style: style,
            styleDegree: style != nil && abs(styleDegree - 1) > 0.001 ? AzureStyleDegree.text(styleDegree) : nil,
            role: role, speakingLanguage: speakingLanguage,
            pitch: AzureVoiceConfig.supportsProsody(voice: voice) ? AzurePitch.text(percent: pitchPercent) : nil,
            outputFormat: outputFormat, maxRequestCharacters: laterRequestSize)
    }

    /// A saved config with these options in place of its own (the editor's Play Sample
    /// with its draft, decision 46).
    func applied(to config: AzureVoiceConfig) -> AzureVoiceConfig {
        var config = config
        config.style = style
        config.styleDegree = style != nil && abs(styleDegree - 1) > 0.001 ? AzureStyleDegree.text(styleDegree) : nil
        config.role = role
        config.speakingLanguage = speakingLanguage
        if AzurePitch.percent(of: config.pitch) != nil || pitchPercent != 0 {
            config.pitch = config.supportsProsody ? AzurePitch.text(percent: pitchPercent) : nil
        }
        config.outputFormat = outputFormat
        return config
    }
}
