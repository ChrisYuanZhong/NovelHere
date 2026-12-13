import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator

// PLAN 8: an intent that can start audio runs in the background and continues in the
// foreground only if background activation fails. Audio that cannot start in the
// background shows as the session refusing to activate (`.sessionActivationFailed`); then,
// if the system allows it, the app comes forward and plays once more.
extension AppIntent {
    /// Before iOS 26 the system does not say: an intent that may come forward
    /// (`ForegroundContinuableIntent`) asks, and the request may be refused.
    @MainActor
    private var canContinueInForeground: Bool {
        if #available(iOS 26, *) {
            systemContext.currentMode.canContinueInForeground
        } else {
            self is any ForegroundContinuableIntent
        }
    }

    /// The locale the intent's reply is spoken in: before iOS 27, the app's.
    @MainActor
    var intentLocale: Locale {
        if #available(iOS 27, *) { systemContext.locale } else { .current }
    }

    /// `start` within the deadline; on a refused session, the foreground and `play()`.
    ///
    /// `start` gets whether its play should wait out a `'!pla'` refusal
    /// (`PlaybackCoordinator.play(retryingRefusal:)`, 0.5 and 1.5 s more): not when the
    /// intent can come to the foreground, which is the remedy for a refusal in the
    /// background and must start inside the same 5 s deadline as the launch and any open
    /// (`IntentDeadline`); so the refusal comes back at once and the fallback runs. When it
    /// cannot come forward (a locked phone in the car), the retries are the only chance, and
    /// they go on even past the deadline (`IntentFailure.overdue` says so). The foreground's
    /// own play waits them out: it has a deadline of its own and nothing to wait for first.
    ///
    /// A play that waited for its chapter and gave way to a later command of the
    /// listener's (`PlaybackError.gaveWay`) ends the intent as done, with nothing said.
    @MainActor
    func startingAudio<Value: Sendable>(
        _ provider: ServicesProvider, intent: IntentDiagnostic.Intent,
        _ start: @escaping @MainActor (NovelHereServices, _ retryingRefusal: Bool) async throws(IntentFailure) -> Value
    ) async throws {
        let retryingRefusal = !canContinueInForeground
        do throws(IntentFailure) {
            _ = try await provider.perform(intent) { services throws(IntentFailure) in
                try await start(services, retryingRefusal)
            }
        } catch .playback(.gaveWay) {
            return
        } catch .playback(.sessionActivationFailed) where canContinueInForeground {
            if #available(iOS 26, *) {
                try await continueInForeground(nil, alwaysConfirm: false)
            } else if let continuable = self as? any ForegroundContinuableIntent {
                try await continuable.requestToContinueInForeground()
            }
            _ = try await IntentFailure.quietlyIfGaveWay {
                try await provider.perform(intent, inForeground: true) { services throws(IntentFailure) in
                    try await IntentFailure.command { () async throws(PlaybackError) in try await services.coordinator.play() }
                }
            }
        }
    }
}
