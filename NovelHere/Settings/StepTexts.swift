import Foundation
import TTSPlanning

// How a skip step reads and looks (requests-9): its distance in words ("30 seconds",
// "2 sentences") on Skip Steps, the Siri Shortcuts page and the full player's VoiceOver
// labels, and the full player's go-back and go-forward symbols in each Button Style
// (requests-10 decision 66).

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
            // Its own key: the catalog's "%lld characters" is the request size (个字符).
            String(
                localized: "Skip Step: %lld characters", defaultValue: "\(amount) characters",
                comment: "A skip step's distance: N characters (字), the unit's own word.")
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

extension StepButtonStyle {
    /// The style's name on Skip Steps → Buttons → Button Style.
    var title: LocalizedStringResource {
        switch self {
        case .arrows:
            LocalizedStringResource(
                "Arrows", comment: "Skip Steps → Button Style: the go-back and go-forward buttons drawn as ◀◀ ▶▶ arrows, with no number (requests-10).")
        case .circularArrows:
            LocalizedStringResource(
                "Circular Arrows", comment: "Skip Steps → Button Style: the go-back and go-forward buttons drawn as circular arrows, numbered with the step's seconds when the symbol has them (requests-10).")
        }
    }

    /// The full player's go-back or go-forward symbol: ◀◀ / ▶▶, or the step's circular arrow
    /// (`SkipStep.symbol`).
    func symbol(_ direction: SeekDirection, step: SkipStep) -> String {
        switch self {
        case .arrows: direction == .backward ? "backward.fill" : "forward.fill"
        case .circularArrows: step.symbol(direction)
        }
    }
}
