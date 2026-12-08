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

/// The editor's rules (design-2 §7.6, §8.2), pure.
enum AzureVoiceEditor {
    struct Change: Equatable {
        var config: AzureVoiceConfig
        var name: String
        var optionsReset = false
    }

    static func apply(
        _ edit: AzureVoiceEdit, to config: AzureVoiceConfig, name: String, catalog: AzureVoiceCatalog?
    ) throws(ConfigSaveFailure) -> Change {
        var change = Change(config: config, name: name)
        switch edit {
        case .name(let new):
            let trimmed = new.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw .emptyName }
            change.name = trimmed
        case .voice(let voice, let display):
            if let catalog, catalog.voice(named: voice.shortName) == nil { throw .voiceNotListed }
            change.config.voice = voice.shortName
            change.config.voiceChoices = [AzureVoiceConfig.VoiceChoice(name: voice.shortName, display: display)]
            change.config.language = nil
            if let style = config.style, !voice.styles.contains(style) {
                change.config.style = nil
                change.config.styleDegree = nil
                change.optionsReset = true
            }
            if let role = config.role, !voice.roles.contains(role) {
                change.config.role = nil
                change.optionsReset = true
            }
            if let language = config.speakingLanguage,
               !voice.isMultilingual || !voice.speakingLanguages.contains(where: { $0.caseInsensitiveCompare(language) == .orderedSame }) {
                change.config.speakingLanguage = nil
                change.optionsReset = true
            }
            if voice.isFixedSpeed, config.pitch != nil {
                change.config.pitch = nil
                change.optionsReset = true
            }
        case .pitch(let percent):
            guard AzurePitch.range.contains(percent) else { throw .invalidPitch }
            change.config.pitch = AzurePitch.text(percent: percent)
        case .style(let style):
            change.config.style = style?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            if change.config.style == nil { change.config.styleDegree = nil }
        case .styleDegree(let degree):
            change.config.styleDegree = degree.map {
                AzureStyleDegree.text(min(max($0, AzureStyleDegree.range.lowerBound), AzureStyleDegree.range.upperBound))
            }
        case .role(let role):
            change.config.role = role?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        case .speakingLanguage(let language):
            change.config.speakingLanguage = language?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        case .outputFormat(let format):
            change.config.outputFormat = format.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                ?? AzureVoiceConfig.defaultOutputFormat
        }
        return change
    }
}

/// The pitch as `<prosody pitch>` takes it: a signed percentage ("+10%", "-5%").
public enum AzurePitch {
    /// The percentages the editor offers (design-2 §8.2).
    public static let range = -50...50

    /// "+10%" for 10, "-5%" for -5; nil for 0 (no markup).
    public static func text(percent: Int) -> String? {
        guard percent != 0 else { return nil }
        return percent > 0 ? "+\(percent)%" : "\(percent)%"
    }

    /// The percentage of a stored pitch ("+10%", "10%", "-5%"); 0 for none; nil for a
    /// pitch in another form (Hz, a named level, a number no percentage can be: "inf%",
    /// "1e400%"), which the slider can't show.
    public static func percent(of text: String?) -> Int? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return 0 }
        guard text.hasSuffix("%"), let value = Double(text.dropLast())?.rounded(), value.isFinite,
              value.magnitude <= 1_000_000 else { return nil }
        return Int(value)
    }
}

/// The style strength as `styledegree` takes it: one decimal in the POSIX form ("1.5").
public enum AzureStyleDegree {
    /// The strengths the editor offers; a value outside is clamped to it.
    public static let range = 0.1...2.0

    public static func text(_ degree: Double) -> String {
        // A stored value is untrusted: one that is not a number reads as the default 1.
        let degree = degree.isFinite ? min(max(degree, -1_000_000), 1_000_000) : 1
        let tenths = Int((degree * 10).rounded())
        return "\(tenths / 10).\(tenths % 10)"
    }

    /// The value of a stored strength; nil for none, and for one that is not a finite number.
    public static func value(of text: String?) -> Double? {
        text.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }.flatMap { $0.isFinite ? $0 : nil }
    }
}

extension String {
    fileprivate var nonEmpty: String? { isEmpty ? nil : self }
}
