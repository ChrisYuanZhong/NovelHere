import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator

/// PLAN 8 `TogglePlayPause` (Shortcuts app, the Action button): pauses while audio plays,
/// else resumes active listening or continues from saved progress.
/// `ForegroundContinuableIntent`: `supportedModes`' `.foreground(.dynamic)` before iOS 26.
struct TogglePlayPauseIntent: AudioPlaybackIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Audiobook Play or Pause"
    static let description = IntentDescription("Pauses listening, or continues it when paused.")
    @available(iOS 26, *)
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    @available(iOS 27, *)
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Dependency private var provider: ServicesProvider

    /// Keep a live or pending toggle on the coordinator's command queue. An idle
    /// placeholder can belong to a different book from the one last heard.
    @MainActor
    static func usesLivePlayer(_ snapshot: NowPlayingSnapshot) -> Bool {
        guard let open = snapshot.book?.bookID else { return false }
        return open == snapshot.activeBookID || AppModel.isAudible(snapshot.state)
            || snapshot.isPlayStarting || snapshot.isPlayWaiting || snapshot.isCheckingForMix
    }

    @MainActor
    static func toggle(_ services: NovelHereServices, retryingRefusal: Bool) async throws(IntentFailure) {
        if usesLivePlayer(services.coordinator.snapshot) {
            try await IntentFailure.command { () async throws(PlaybackError) in
                try await services.coordinator.togglePlayPause(retryingRefusal: retryingRefusal)
            }
        } else {
            let plan = try await ContinueListeningIntent.plan(services)
            _ = try await plan.run(services, retryingRefusal: retryingRefusal)
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await startingAudio(provider, intent: .togglePlayPause) { services, retryingRefusal throws(IntentFailure) in
            try await TogglePlayPauseIntent.toggle(services, retryingRefusal: retryingRefusal)
        }
        return .result()
    }
}
