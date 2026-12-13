import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator

/// PLAN 8 `SetSleepTimer`: App Shortcut 4, "Audiobook sleep timer" / "听书定时关闭", and
/// with an option, "Audiobook stop at end of chapter" / "听书本章结束后停止". With no option
/// the app's one length runs (`SleepTimerLength`, requests-4 decision 23), the one the player
/// and Settings → Siri Shortcuts show; a length said becomes it. The coordinator fades out
/// and pauses when it runs out; with Count Only Listening Time on (decision 119) the reply
/// says the minutes are minutes of listening.
struct SetSleepTimerIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Audiobook Sleep Timer"
    static let description = IntentDescription(
        "Stops listening after the length set in NovelHere, after 15, 30 or 60 minutes, or at the end of the chapter, or turns the timer off.")
    @available(iOS 26, *)
    static let supportedModes: IntentModes = .background
    @available(iOS 27, *)
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: "Sleep Timer", description: "Leave empty for the sleep timer length set in NovelHere.")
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
        let length = SleepTimerLength()
        let setting = SleepTimerOption.setting(for: timer, length: length)
        let countsListeningOnly = try await provider.perform(.setSleepTimer, option: timer?.diagnosticOption) {
            services throws(IntentFailure) in
            await services.coordinator.setSleepTimer(setting)
            return services.coordinator.sleepTimerCountsListeningOnly
        }
        // The one length the player and the Siri Shortcuts page show.
        length.adopt(setting)
        let reply = SleepTimerOption.reply(to: setting, countsListeningOnly: countsListeningOnly, in: intentLocale)
        return .result(dialog: IntentDialog(reply))
    }
}
