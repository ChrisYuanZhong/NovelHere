import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator

/// PLAN 8 `Navigate`: App Shortcut 3, "Audiobook go back", "Audiobook last paragraph",
/// "听书上一章"; the Shortcuts app shows one tile per move ("Last Paragraph"). Go Back / Go
/// Forward and Jump Back / Jump Forward move by Siri's own steps (跳转步长 → Siri Only,
/// requests-9), also when run from the Shortcuts app. Playback keeps playing if it was, and
/// stays paused if it was.
struct NavigateIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Audiobook Move"
    static let description = IntentDescription(
        "Moves back or forward by the steps set for shortcuts in NovelHere, or to the last or next sentence, paragraph or chapter.")
    @available(iOS 26, *)
    static let supportedModes: IntentModes = .background
    @available(iOS 27, *)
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
        _ = try await IntentFailure.quietlyIfGaveWay {
            try await provider.perform(.navigate, option: move.diagnosticOption) { services throws(IntentFailure) in
                try await IntentFailure.command { () async throws(PlaybackError) in try await services.navigate(action) }
            }
        }
        return .result()
    }
}
