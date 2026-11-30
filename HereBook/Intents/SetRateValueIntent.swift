import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator

/// PLAN 8 `SetRateValue` (Shortcuts app, for automations): a speed as a number, 0.5× to 2×,
/// on the app's 0.05 grid like every other way in (design-2 §1.2: "Set Speed 1.333" sets
/// 1.35, so it buys no audio family of its own).
struct SetRateValueIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Audiobook Set Speed"
    static let description = IntentDescription("Sets the reading speed to a number from 0.5 to 2.")
    static let supportedModes: IntentModes = .background
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: "Speed", default: 1, inclusiveRange: (0.5, 2))
    var speed: Double

    static var parameterSummary: some ParameterSummary {
        Summary("Set speed to \(\.$speed)")
    }

    @Dependency private var provider: ServicesProvider

    @MainActor
    func perform() async throws -> some IntentResult {
        let rate = Self.rate(for: speed)
        try await provider.perform("SetRateValue") { services throws(IntentFailure) in
            await services.coordinator.setRate(rate)
        }
        return .result()
    }

    /// The speed set for a number: clamped to 0.5–2 and rounded to the 0.05 grid.
    nonisolated static func rate(for speed: Double) -> Double {
        PlaybackRate.normalized(speed)
    }
}
