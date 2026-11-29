import Foundation
import TTSControl
import TTSPlanning

// How the options of 缓冲与离线 and 朗读 are worded. Durations and sizes come from the
// system's formatters, which follow the app's language.

/// "10 minutes", "4 seconds", in the app's language.
func durationText(seconds: Int) -> String {
    Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .wide))
}

extension BufferSettings.Behind {
    var text: String {
        switch self {
        case .audioMinutes(0): String(localized: "None")
        case .audioMinutes(let minutes): durationText(seconds: minutes * 60)
        case .chapter: String(localized: "This Chapter")
        case .keepAll: String(localized: "Keep Everything")
        }
    }
}

extension LocalVoiceGrace {
    var text: String {
        switch self {
        case .immediately: String(localized: "Don't Wait")
        case .never: String(localized: "Never Use On-Device Voice")
        default: durationText(seconds: Int(seconds ?? 0))
        }
    }
}
