import Foundation
import TTSControl

// The pricing tier of a config's key (PLAN 5.3) as Advanced's Pricing Tier picker shows it.
extension ConfigTier {
    var text: String {
        switch self {
        case .f0: String(localized: "Free (F0)")
        case .s0: String(localized: "Paid (S0)")
        case .unknown: String(localized: "Not Sure")
        }
    }
}
