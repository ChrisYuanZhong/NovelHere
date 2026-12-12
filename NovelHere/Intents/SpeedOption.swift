import AppIntents
import ListeningContracts
import ListeningCoordinator

/// The options of PLAN 8's `SetRate` shortcut ("Audiobook faster", "听书加快"): one step
/// faster or slower on the app's speed list within the voice's own range, normal speed, or
/// one of the presets from 0.5× to 2×, the speeds every voice that changes speed makes
/// (design-2 §1.2: the 2.5× and 3× presets are gone). A title is the words said after the
/// app name, never starting with it: Siri hears titles only, not synonyms (see
/// `NavigateOption`).
enum SpeedOption: String, AppEnum {
    case faster, slower, normal
    case x0_5, x0_75, x1_25, x1_5, x1_75, x2

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Speed"

    static let caseDisplayRepresentations: [SpeedOption: DisplayRepresentation] = [
        .faster: "Faster",
        .slower: "Slower",
        .normal: "Normal Speed",
        .x0_5: "0.5×",
        .x0_75: "0.75×",
        .x1_25: "1.25×",
        .x1_5: "1.5×",
        .x1_75: "1.75×",
        .x2: "2×",
    ]

    /// Every speed Faster and Slower may step to: the lock screen's 0.5× to 2×
    /// (`RemoteCommandConfiguration.supportedRates`), with 0.25× below and 2.5× to 4× above
    /// for a voice that makes them (an OpenAI-compatible voice).
    static let allSteps: [Double] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 3.5, 4]

    /// The speeds Faster and Slower step through for a voice that makes `range`.
    static func steps(in range: ClosedRange<Double>) -> [Double] {
        allSteps.filter(range.contains)
    }

    /// The speed to set when playback runs at `current` on a voice that makes `range`.
    /// Faster and Slower go to the next step above or below within the range (a free speed
    /// between two steps, such as 1.35 from "Set Speed", goes to the nearer one in that
    /// direction) and stay put at the ends; they never move the other way.
    func rate(from current: Double, in range: ClosedRange<Double> = PlaybackRate.range) -> Double {
        let tolerance = 0.001
        let steps = Self.steps(in: range)
        switch self {
        case .faster: return steps.first { $0 > current + tolerance } ?? max(current, steps.last ?? current)
        case .slower: return steps.last { $0 < current - tolerance } ?? min(current, steps.first ?? current)
        case .normal: return PlaybackRate.normal
        case .x0_5: return 0.5
        case .x0_75: return 0.75
        case .x1_25: return 1.25
        case .x1_5: return 1.5
        case .x1_75: return 1.75
        case .x2: return 2
        }
    }

    /// The speed to set when playback runs at `current` on a voice with `support`; nil for
    /// a Fixed Speed voice, which always speaks at 1×: nothing changes, the stored speed
    /// included, as storing a speed it does not make would only change the other voices
    /// (owner, 2026-12-08).
    func rate(from current: Double, for support: SpeedSupport) -> Double? {
        guard case .adjustable(let range) = support else { return nil }
        return rate(from: current, in: range)
    }
}
