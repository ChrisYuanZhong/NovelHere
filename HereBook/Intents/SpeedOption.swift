import AppIntents
import ListeningContracts
import ListeningCoordinator

/// The options of PLAN 8's `SetRate` shortcut ("Audiobook faster", "听书加快"): one step
/// faster or slower on the app's speed list, normal speed, or one of the presets from 0.75x
/// to 3x.
enum SpeedOption: String, AppEnum {
    case faster, slower, normal
    case x0_75, x1_25, x1_5, x1_75, x2, x2_5, x3

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Speed"

    static let caseDisplayRepresentations: [SpeedOption: DisplayRepresentation] = [
        .faster: "Faster",
        .slower: "Slower",
        .normal: "Normal Speed",
        .x0_75: "0.75×",
        .x1_25: "1.25×",
        .x1_5: "1.5×",
        .x1_75: "1.75×",
        .x2: "2×",
        .x2_5: "2.5×",
        .x3: "3×",
    ]

    /// The speeds Faster and Slower step through: the speed menu's and the lock screen's
    /// (`RemoteCommandConfiguration.supportedRates`), within what the coordinator plays.
    static let steps = RemoteCommandConfiguration().supportedRates.filter { PlaybackRate.range.contains($0) }.sorted()

    /// The speed to set when playback runs at `current`. Faster and Slower go to the next
    /// step above or below (a speed between two steps goes to the nearer one in that
    /// direction) and stay put at the ends.
    func rate(from current: Double) -> Double {
        let tolerance = 0.001
        switch self {
        case .faster: return Self.steps.first { $0 > current + tolerance } ?? Self.steps.last ?? current
        case .slower: return Self.steps.last { $0 < current - tolerance } ?? Self.steps.first ?? current
        case .normal: return PlaybackRate.normal
        case .x0_75: return 0.75
        case .x1_25: return 1.25
        case .x1_5: return 1.5
        case .x1_75: return 1.75
        case .x2: return 2
        case .x2_5: return 2.5
        case .x3: return 3
        }
    }
}
