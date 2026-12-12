import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator

/// PLAN 8 `TogglePlayPause` (Shortcuts app, the Action button): pauses while audio plays,
/// else plays the open book from its playhead.
struct TogglePlayPauseIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Audiobook Play or Pause"
    static let description = IntentDescription("Pauses listening, or continues it when paused.")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Dependency private var provider: ServicesProvider

    @MainActor
    func perform() async throws -> some IntentResult {
        try await startingAudio(provider, intent: .togglePlayPause) { services, retryingRefusal throws(IntentFailure) in
            try await IntentFailure.command { () async throws(PlaybackError) in
                try await services.coordinator.togglePlayPause(retryingRefusal: retryingRefusal)
            }
        }
        return .result()
    }
}
