import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator

/// PLAN 8 `SetRate`: App Shortcut 5, "Audiobook faster" / "听书加快". It sets the speed of
/// the voice playing now, or of the current voice while paused (requests-6 decision 49):
/// Faster and Slower within that voice's range, the presets 0.5× to 2× (design-2 §1.2);
/// the current sentence starts again at it (decision 50). Siri says the new speed, as
/// Faster and Slower are relative. A Fixed Speed voice (`SpeedSupport.fixed`) is left as
/// it is, its stored speed included, and Siri says it always speaks at 1× (owner,
/// 2026-12-08): storing a speed it does not make would only change the other voices.
struct SetRateIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Audiobook Speed"
    static let description = IntentDescription("Reads faster or slower, at normal speed, or at a speed from 0.5× to 2×.")
    @available(iOS 26, *)
    static let supportedModes: IntentModes = .background
    @available(iOS 27, *)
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
        let rate = try await provider.perform(.setRate, option: speed.diagnosticOption) { services throws(IntentFailure) -> Double? in
            let snapshot = services.coordinator.snapshot
            guard let rate = speed.rate(from: snapshot.rate, for: snapshot.speedSupport) else { return nil }
            await services.coordinator.setRate(rate)
            return services.coordinator.snapshot.rate
        }
        guard let rate else { return .result(dialog: "This voice always speaks at 1×.") }
        return .result(dialog: "Speed \(PlayerFormat.rate(rate)).")
    }
}
