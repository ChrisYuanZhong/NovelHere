import AppIntents
import ListeningContracts
import ListeningCoordinator

/// The options of PLAN 8's `SetRate` shortcut ("Audiobook faster", "听书加快"): one step
/// faster or slower on the app's speed list, normal speed, or one of the presets from 0.5×
/// to 2×, the speeds a voice can make (design-2 §1.2: 2.5× and 3× are gone). Titles carry
/// the "Audiobook" prefix for the Shortcuts app's tiles; the plain names are the synonyms
/// Siri listens for (see `NavigateOption`).
enum SpeedOption: String, AppEnum {
    case faster, slower, normal
    case x0_5, x0_75, x1_25, x1_5, x1_75, x2

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Speed"

    static let caseDisplayRepresentations: [SpeedOption: DisplayRepresentation] = [
        .faster: DisplayRepresentation(title: "Audiobook Faster", synonyms: ["Faster"]),
        .slower: DisplayRepresentation(title: "Audiobook Slower", synonyms: ["Slower"]),
        .normal: DisplayRepresentation(title: "Audiobook Normal Speed", synonyms: ["Normal Speed"]),
        .x0_5: DisplayRepresentation(title: "Audiobook 0.5×", synonyms: ["0.5×"]),
        .x0_75: DisplayRepresentation(title: "Audiobook 0.75×", synonyms: ["0.75×"]),
        .x1_25: DisplayRepresentation(title: "Audiobook 1.25×", synonyms: ["1.25×"]),
        .x1_5: DisplayRepresentation(title: "Audiobook 1.5×", synonyms: ["1.5×"]),
        .x1_75: DisplayRepresentation(title: "Audiobook 1.75×", synonyms: ["1.75×"]),
        .x2: DisplayRepresentation(title: "Audiobook 2×", synonyms: ["2×"]),
    ]

    /// The speeds Faster and Slower step through: the speed menu's and the lock screen's
    /// (`RemoteCommandConfiguration.supportedRates`), within what the coordinator plays.
    static let steps = RemoteCommandConfiguration().supportedRates.filter { PlaybackRate.range.contains($0) }.sorted()

    /// The speed to set when playback runs at `current`. Faster and Slower go to the next
    /// step above or below (a free speed between two steps, such as 1.35 from "Set Speed",
    /// goes to the nearer one in that direction) and stay put at the ends.
    func rate(from current: Double) -> Double {
        let tolerance = 0.001
        switch self {
        case .faster: return Self.steps.first { $0 > current + tolerance } ?? Self.steps.last ?? current
        case .slower: return Self.steps.last { $0 < current - tolerance } ?? Self.steps.first ?? current
        case .normal: return PlaybackRate.normal
        case .x0_5: return 0.5
        case .x0_75: return 0.75
        case .x1_25: return 1.25
        case .x1_5: return 1.5
        case .x1_75: return 1.75
        case .x2: return 2
        }
    }
}
