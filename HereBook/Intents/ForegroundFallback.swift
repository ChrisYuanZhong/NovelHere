import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator

// PLAN 8: an intent that can start audio runs in the background and continues in the
// foreground only if background activation fails. Audio that cannot start in the
// background shows as the session refusing to activate (`.sessionActivationFailed`); then,
// if the system allows it, the app comes forward and plays once more.
extension AppIntent {
    /// `start` within the deadline; on a refused session, the foreground and `play()`.
    @MainActor
    func startingAudio<Value: Sendable>(
        _ provider: ServicesProvider, intent: IntentDiagnostic.Intent,
        _ start: @escaping @MainActor (HereBookServices) async throws(IntentFailure) -> Value
    ) async throws {
        do throws(IntentFailure) {
            _ = try await provider.perform(intent, start)
        } catch .playback(.sessionActivationFailed) where systemContext.currentMode.canContinueInForeground {
            try await continueInForeground(nil, alwaysConfirm: false)
            _ = try await provider.perform(intent, inForeground: true) { services throws(IntentFailure) in
                try await IntentFailure.command { () async throws(PlaybackError) in try await services.coordinator.play() }
            }
        }
    }
}
