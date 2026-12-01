import Foundation
import TTSPlanning

// How a skip step reads and looks (requests-9): its distance in words ("30 seconds",
// "2 sentences") on Skip Steps, the Siri Shortcuts page and the full player's VoiceOver
// labels, and the full player's go-back and go-forward symbols.

extension SkipStep {
    /// "30 seconds", "1 minute", "2 sentences", "3 paragraphs", "100 characters", in the
    /// app's language (plural forms from the catalog).
    var distance: String {
        let amount = amount
        return switch unit {
        case .second:
            String(localized: "\(amount) seconds", comment: "A skip step's distance: N seconds of listening (秒).")
        case .minute:
            String(localized: "\(amount) minutes", comment: "A skip step's distance: N minutes of listening (分钟).")
        case .sentence:
            String(localized: "\(amount) sentences", comment: "A skip step's distance: N sentences (句).")
        case .paragraph:
            String(localized: "\(amount) paragraphs", comment: "A skip step's distance: N paragraphs (段).")
        case .character:
            String(localized: "\(amount) characters", comment: "Advanced: a request size.")
        }
    }

    /// The seconds SF Symbols draws in `gobackward.N` / `goforward.N`.
    static let numberedSymbolSeconds: Set<Int> = [5, 10, 15, 30, 45, 60, 75, 90]

    /// The full player's go-back or go-forward symbol for this step: the numbered one when
    /// the step is a time SF Symbols draws (a minute is `.60`), else the plain arrow.
    func symbol(_ direction: SeekDirection) -> String {
        let name = direction == .backward ? "gobackward" : "goforward"
        guard let seconds, seconds.rounded() == seconds, Self.numberedSymbolSeconds.contains(Int(seconds)) else {
            return name
        }
        return "\(name).\(Int(seconds))"
    }
}
