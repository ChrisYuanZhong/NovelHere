import Foundation
import Listening
import TTSConfig

/// The voice editor's draft (decision 46, the way an iOS Contacts card is edited): what the
/// page shows, made from the saved voice when the page opens. Nothing is saved until the
/// checkmark, which saves every change at once; Back with changes asks before it drops them.
struct VoiceEditorDraft: Equatable {
    var name: String
    /// A voice chosen in the picker; nil is the saved one.
    var voice: AzureVoiceInfo?
    var options: AzureOptionValues
    /// Use This Voice.
    var isEnabled: Bool
    /// The voice's own speed (requests-6 decision 49), `PlaybackRate.range`.
    var speed: Double
    /// The day the key's usage month starts (1...28, UTC; owner question 24), on Advanced.
    var usageResetDay: Int
    /// The saved Use This Voice, speed and usage day the draft started from or last
    /// followed (`follow`).
    private var savedIsEnabled: Bool
    private var savedSpeed: Double
    private var savedUsageResetDay: Int

    /// The saved voice, unchanged; nil for a config the editor can't show.
    init?(_ saved: ConfigSummary) {
        guard let azure = saved.azure else { return nil }
        name = saved.name
        voice = nil
        options = AzureOptionValues(azure, summary: saved)
        isEnabled = saved.isEnabled
        speed = saved.speed
        usageResetDay = saved.usageResetDay
        savedIsEnabled = saved.isEnabled
        savedSpeed = saved.speed
        savedUsageResetDay = saved.usageResetDay
    }

    /// The saved speed or Use This Voice changed outside the editor (the player's speed, its
    /// own voice list's switch, Siri, the lock screen), or the usage day by another voice on
    /// the key: a field not changed here follows it,
    /// so the untouched editor shows no checkmark and never saves the old value back.
    mutating func follow(_ saved: ConfigSummary) {
        if isEnabled == savedIsEnabled { isEnabled = saved.isEnabled }
        if abs(speed - savedSpeed) <= 0.001 { speed = saved.speed }
        if usageResetDay == savedUsageResetDay { usageResetDay = saved.usageResetDay }
        savedIsEnabled = saved.isEnabled
        savedSpeed = saved.speed
        savedUsageResetDay = saved.usageResetDay
    }

    /// The name as it is saved.
    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The checkmark can save: a voice needs a name.
    var canSave: Bool { !trimmedName.isEmpty }

    /// A voice chosen in the picker: options it lacks are reset (the rules of design-2
    /// §8.2). Choosing the saved voice again leaves no voice change. Returns whether an
    /// option was reset ("Some options were reset for this voice.").
    mutating func choose(_ new: AzureVoiceInfo, savedVoice: String) -> Bool {
        let adapted = options.adapted(to: new)
        options = adapted.values
        voice = new.shortName == savedVoice ? nil : new
        return adapted.wasReset
    }

    /// What differs from `saved`, as one save: the voice first (the facade resets what the
    /// new voice lacks, then the options set after it stay), then the name and the options,
    /// then the columns.
    func changes(from saved: ConfigSummary) -> AzureVoiceChanges {
        guard let azure = saved.azure else { return AzureVoiceChanges() }
        let stored = AzureOptionValues(azure, summary: saved)
        var changes = AzureVoiceChanges()
        if let voice, voice.shortName != azure.voice {
            changes.edits.append(.voice(voice, display: AzureSetupText.voiceName(voice)))
        }
        if trimmedName != saved.name { changes.edits.append(.name(trimmedName)) }
        if options.pitchPercent != stored.pitchPercent { changes.edits.append(.pitch(percent: options.pitchPercent)) }
        if options.style != stored.style { changes.edits.append(.style(options.style)) }
        if abs(options.styleDegree - stored.styleDegree) > 0.001 {
            changes.edits.append(.styleDegree(abs(options.styleDegree - 1) < 0.001 ? nil : options.styleDegree))
        }
        if options.role != stored.role { changes.edits.append(.role(options.role)) }
        if options.speakingLanguage != stored.speakingLanguage {
            changes.edits.append(.speakingLanguage(options.speakingLanguage))
        }
        if options.outputFormat != stored.outputFormat { changes.edits.append(.outputFormat(options.outputFormat)) }
        if options.laterRequestSize != stored.laterRequestSize { changes.requestSize = options.laterRequestSize }
        if options.firstRequestSize != stored.firstRequestSize { changes.firstRequestSize = options.firstRequestSize }
        if options.tier != stored.tier { changes.tier = options.tier }
        if isEnabled != saved.isEnabled { changes.isEnabled = isEnabled }
        if abs(speed - saved.speed) > 0.001 { changes.speed = speed }
        if usageResetDay != saved.usageResetDay { changes.usageResetDay = usageResetDay }
        return changes
    }

    /// The checkmark shows and Back asks: something differs from the saved voice.
    func hasChanges(from saved: ConfigSummary) -> Bool {
        !changes(from: saved).isEmpty
    }

    /// The settings as they would be saved, for Play Sample: the chosen voice, then the
    /// options for it.
    func config(_ saved: AzureVoiceConfig) -> AzureVoiceConfig {
        var config = saved
        if let voice {
            config.voice = voice.shortName
            config.voiceChoices = [AzureVoiceConfig.VoiceChoice(name: voice.shortName, display: AzureSetupText.voiceName(voice))]
        }
        return options.applied(to: config)
    }
}
