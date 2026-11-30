import AppIntents
import Listening
import ListeningCoordinator

/// PLAN 8 `SetRate`: App Shortcut 4, "Audiobook faster" / "听书加快". The speed is kept as
/// the setting; the audio after the sentence playing is synthesized at it (0.5x-2x; the
/// 2.5x and 3x options are clamped to 2x). Siri says the new speed, as Faster
/// and Slower are relative.
struct SetRateIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Change Speed"
    static let description = IntentDescription("Reads faster or slower, at normal speed, or at a speed from 0.75× to 3×.")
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
        let rate = try await provider.perform("SetRate") { services throws(IntentFailure) in
            let rate = speed.rate(from: services.coordinator.snapshot.rate)
            await services.coordinator.setRate(rate)
            return services.coordinator.snapshot.rate
        }
        return .result(dialog: "Speed \(PlayerFormat.rate(rate)).")
    }
}
