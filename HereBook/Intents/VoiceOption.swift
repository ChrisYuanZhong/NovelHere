import AppIntents
import Foundation
import ListeningShared

/// The options of PLAN 8's `SwitchVoice` shortcut ("Audiobook use on-device voice",
/// "听书用本地语音"). The on-device voice is always 本地语音 in Chinese. A title is the
/// words said after "use" / 用, never starting with the app name: Siri hears titles only,
/// not synonyms (see `NavigateOption`).
enum VoiceOption: String, AppEnum {
    case primaryCloud, nextCloud, onDevice, automatic

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Voice"

    static let caseDisplayRepresentations: [VoiceOption: DisplayRepresentation] = [
        .primaryCloud: "Primary Server Voice",
        .nextCloud: "Next Server Voice",
        .onDevice: "On-device Voice",
        .automatic: "Automatic Voice",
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
            return "No server voice is available, so the on-device voice reads."
        }
        switch self {
        case .primaryCloud: return "Using the primary server voice."
        case .nextCloud: return "Using the next server voice."
        case .onDevice: return "Using the on-device voice."
        case .automatic: return "Choosing the voice automatically."
        }
    }
}
