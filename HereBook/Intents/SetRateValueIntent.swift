import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator

/// PLAN 8 `SetRateValue` (Shortcuts app, for automations): a speed as a number, 0.5× to 2×.
struct SetRateValueIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Set Speed"
    static let description = IntentDescription("Sets the reading speed to a number from 0.5 to 3.")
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
        let rate = PlaybackRate.clamped(speed)
        try await provider.perform("SetRateValue") { services throws(IntentFailure) in
            await services.coordinator.setRate(rate)
        }
        return .result()
    }
}
