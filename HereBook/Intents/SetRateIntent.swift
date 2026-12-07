import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator

/// PLAN 8 `SetRate`: App Shortcut 5, "Audiobook faster" / "听书加快". It sets the speed of
/// the voice playing now, or of the current voice while paused (requests-6 decision 49):
/// Faster and Slower within that voice's range, the presets 0.5× to 2× (design-2 §1.2);
/// the current sentence starts again at it (decision 50). Siri says the new speed, as
/// Faster and Slower are relative.
struct SetRateIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Audiobook Speed"
    static let description = IntentDescription("Reads faster or slower, at normal speed, or at a speed from 0.5× to 2×.")
    static let supportedModes: IntentModes = .background
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: "Speed")
    var speed: SpeedOption

    static var parameterSummary: some ParameterSummary {
        Summary("Speed: \(\.$speed)")
    }

    @Dependency private var provider: ServicesProvider

    init() {}

    init(speed: SpeedOption) {
        self.speed = speed
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let speed = speed
        let rate = try await provider.perform(.setRate, option: speed.diagnosticOption) { services throws(IntentFailure) in
            let snapshot = services.coordinator.snapshot
            let range: ClosedRange<Double> = if case .adjustable(let range) = snapshot.speedSupport {
                range
            } else {
                PlaybackRate.range
            }
            let rate = speed.rate(from: snapshot.rate, in: range)
            await services.coordinator.setRate(rate)
            return services.coordinator.snapshot.rate
        }
        return .result(dialog: "Speed \(PlayerFormat.rate(rate)).")
    }
}
