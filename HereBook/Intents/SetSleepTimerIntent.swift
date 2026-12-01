import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator

/// PLAN 8 `SetSleepTimer`: App Shortcut 4, "Audiobook sleep timer" / "听书定时关闭", and
/// with an option, "Audiobook stop at end of chapter" / "听书本章结束后停止". With no option
/// the length set on Settings → Siri Shortcuts runs (requests-4 decision 23). The
/// coordinator fades out and pauses when it runs out.
struct SetSleepTimerIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Audiobook Sleep Timer"
    static let description = IntentDescription(
        "Stops listening after the length set in HereBook, after 15, 30 or 60 minutes, or at the end of the chapter, or turns the timer off.")
    static let supportedModes: IntentModes = .background
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: "Sleep Timer", description: "Leave empty for the length set on HereBook's Siri Shortcuts page.")
    var timer: SleepTimerOption?

    static var parameterSummary: some ParameterSummary {
        Summary("Sleep timer: \(\.$timer)")
    }

    @Dependency private var provider: ServicesProvider

    init() {}

    init(timer: SleepTimerOption?) {
        self.timer = timer
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let setting = SleepTimerOption.setting(for: timer, length: SiriSleepTimerLength())
        try await provider.perform(.setSleepTimer, option: timer?.diagnosticOption) { services throws(IntentFailure) in
            await services.coordinator.setSleepTimer(setting)
        }
        return .result(dialog: IntentDialog(SleepTimerOption.reply(to: setting, in: systemContext.locale)))
    }
}
