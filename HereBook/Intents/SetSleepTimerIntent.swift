import AppIntents
import Listening
import ListeningCoordinator

/// PLAN 8 `SetSleepTimer`: App Shortcut 5, "Audiobook stop at end of chapter" /
/// "听书本章结束后停止". The coordinator fades out and pauses when it runs out.
struct SetSleepTimerIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Set Sleep Timer"
    static let description = IntentDescription("Stops listening after 15, 30 or 60 minutes or at the end of the chapter, or turns the timer off.")
    static let supportedModes: IntentModes = .background
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: "Sleep Timer")
    var timer: SleepTimerOption

    static var parameterSummary: some ParameterSummary {
        Summary("Sleep timer: \(\.$timer)")
    }

    @Dependency private var provider: ServicesProvider

    init() {}

    init(timer: SleepTimerOption) {
        self.timer = timer
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let timer = timer
        try await provider.perform("SetSleepTimer") { services throws(IntentFailure) in
            await services.coordinator.setSleepTimer(timer.setting)
        }
        return .result(dialog: IntentDialog(timer.reply(in: systemContext.locale)))
    }
}
