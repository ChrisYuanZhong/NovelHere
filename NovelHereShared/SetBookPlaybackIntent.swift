import AppIntents
#if !NOVELHERE_WIDGETS
import Listening
import ListeningContracts
import ListeningCoordinator
#endif

/// Keep the stateful control, but treat a tap as Play or Pause even if its display is stale.
/// WidgetKit supplies a target based on the displayed value. The player decides the action.
struct SetBookPlaybackIntent: SetValueIntent, AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Audiobook Play or Pause"
    static let isDiscoverable = false
    @available(iOS 26, *)
    static let supportedModes: IntentModes = .background
    @available(iOS 27, *)
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: "Playing") var value: Bool

    #if NOVELHERE_WIDGETS
    func perform() async throws -> some IntentResult { .result() }
    #else
    @Dependency private var provider: ServicesProvider

    @MainActor
    func perform() async throws -> some IntentResult {
        defer { provider.refreshBookControl(expected: value) }
        try await startingAudio(provider, intent: .controlToggle) { services, retryingRefusal throws(IntentFailure) in
            try await IntentFailure.command { () async throws(PlaybackError) in
                try await services.coordinator.togglePlayPause(retryingRefusal: retryingRefusal)
            }
        }
        return .result()
    }
    #endif
}
