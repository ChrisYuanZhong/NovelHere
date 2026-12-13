import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator

/// PLAN 8 `StopPlayback` (Shortcuts app): stops and lets go of the audio session and Now
/// Playing (PLAN 7). The book stays open and keeps its listening position: only the app's own
/// Stop (Stop Listening, decision 68) removes it.
struct StopPlaybackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Audiobook Stop"
    static let description = IntentDescription("Stops listening and leaves the lock screen's player. The place in the book is kept.")
    @available(iOS 26, *)
    static let supportedModes: IntentModes = .background
    @available(iOS 27, *)
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Dependency private var provider: ServicesProvider

    @MainActor
    func perform() async throws -> some IntentResult {
        try await provider.perform(.stopPlayback) { services throws(IntentFailure) in
            await services.coordinator.stop()
        }
        return .result()
    }
}
