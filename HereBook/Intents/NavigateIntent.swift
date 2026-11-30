import AppIntents
import Listening
import ListeningCoordinator

/// PLAN 8 `Navigate`: App Shortcut 3, "Audiobook go back", "Audiobook last chapter",
/// "听书上一章". The step sizes come from 跳转步长 (`StepSettings`). Playback keeps playing if
/// it was, and stays paused if it was.
struct NavigateIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Move in Book"
    static let description = IntentDescription(
        "Goes back or forward by the steps set in HereBook, or to the last or next sentence, paragraph or chapter.")
    static let supportedModes: IntentModes = .background
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: "Move")
    var move: NavigateOption

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$move)")
    }

    @Dependency private var provider: ServicesProvider

    init() {}

    init(move: NavigateOption) {
        self.move = move
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let action = move.action
        try await provider.perform("Navigate") { services throws(IntentFailure) in
            try await IntentFailure.command { () async throws(PlaybackError) in try await services.navigate(action) }
        }
        return .result()
    }
}
