import AppIntents
import Foundation
import ListeningShared

/// The options of PLAN 8's `SwitchVoice` shortcut ("Audiobook use on-device voice",
/// "听书用本地语音"). The on-device voice is always 本地语音 in Chinese. Titles carry the
/// "Audiobook" prefix for the Shortcuts app's tiles; the plain names are the synonyms Siri
/// listens for (see `NavigateOption`).
enum VoiceOption: String, AppEnum {
    case primaryCloud, nextCloud, onDevice, automatic

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Voice"

    static let caseDisplayRepresentations: [VoiceOption: DisplayRepresentation] = [
        .primaryCloud: DisplayRepresentation(title: "Audiobook Use Primary Cloud Voice", synonyms: ["Primary Cloud Voice"]),
        .nextCloud: DisplayRepresentation(title: "Audiobook Use Next Cloud Voice", synonyms: ["Next Cloud Voice"]),
        .onDevice: DisplayRepresentation(title: "Audiobook Use On-device Voice", synonyms: ["On-device Voice"]),
        .automatic: DisplayRepresentation(title: "Audiobook Automatic Voice", synonyms: ["Automatic"]),
    ]

    /// What the coordinator passes on to the scheduler.
    var preference: VoicePreference {
        switch self {
        case .primaryCloud: .primaryCloud
        case .nextCloud: .nextCloud
        case .onDevice: .onDevice
        case .automatic: .automatic
        }
    }

    /// The option asks for a cloud voice (every one but the on-device voice).
    var wantsCloud: Bool {
        self != .onDevice
    }

    /// What Siri says after the switch. With no cloud voice to be had (none set up, none
    /// usable, or no consent given, which leaves the scheduler without configs) a cloud
    /// choice changes nothing audible, and Siri says so.
    func reply(outlook: CloudOutlook) -> LocalizedStringResource {
        if wantsCloud, case .unavailable(let reason) = outlook, reason != .onDeviceVoiceChosen {
            return "No cloud voice is available, so the on-device voice reads."
        }
        switch self {
        case .primaryCloud: return "Using the primary cloud voice."
        case .nextCloud: return "Using the next cloud voice."
        case .onDevice: return "Using the on-device voice."
        case .automatic: return "Choosing the voice automatically."
        }
    }
}
