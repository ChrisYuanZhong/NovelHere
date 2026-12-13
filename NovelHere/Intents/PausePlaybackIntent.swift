import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator

/// PLAN 8 `PausePlayback`: App Shortcut 2, "Audiobook pause" / "听书暂停". A pause leaves
/// NovelHere ready to continue long after (PLAN 7): the session stays active and Now Playing
/// stays registered.
struct PausePlaybackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Audiobook Pause"
    static let description = IntentDescription("Pauses listening. Continue later with a shortcut or the lock screen.")
    @available(iOS 26, *)
    static let supportedModes: IntentModes = .background
    @available(iOS 27, *)
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Dependency private var provider: ServicesProvider

    @MainActor
    func perform() async throws -> some IntentResult {
        try await provider.perform(.pausePlayback) { services throws(IntentFailure) in
            await services.coordinator.pause()
        }
        return .result()
    }
}
