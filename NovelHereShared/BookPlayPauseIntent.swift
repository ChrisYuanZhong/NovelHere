import AppIntents
#if !NOVELHERE_WIDGETS
import Listening
import ListeningContracts
import ListeningCoordinator
#endif

/// The one button of the book's Live Activity and its Control Center control (decision 151):
/// pauses the book while it is heard, else plays it on. While another app plays, iOS gives
/// the Lock Screen's and the headphones' buttons to that app, so the book has its own.
///
/// Both targets need the type; an intent that plays audio always runs in the app's process,
/// so the extension's `perform` is never called. It stays out of the Shortcuts app, where
/// Audiobook Play or Pause does the same (`TogglePlayPauseIntent`).
struct BookPlayPauseIntent: AudioPlaybackIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Audiobook Play or Pause"
    static let isDiscoverable = false
    @available(iOS 26, *)
    static let supportedModes: IntentModes = .background
    @available(iOS 27, *)
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    #if NOVELHERE_WIDGETS
    func perform() async throws -> some IntentResult { .result() }
    #else
    @Dependency private var provider: ServicesProvider

    @MainActor
    func perform() async throws -> some IntentResult {
        try await startingAudio(provider, intent: .togglePlayPause) { services, retryingRefusal throws(IntentFailure) in
            try await IntentFailure.command { () async throws(PlaybackError) in
                try await services.coordinator.togglePlayPause(retryingRefusal: retryingRefusal)
            }
        }
        provider.showBookActivity()
        return .result()
    }
    #endif
}
