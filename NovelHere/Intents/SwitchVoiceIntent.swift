import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator
import ListeningShared

/// PLAN 8 `SwitchVoice`: App Shortcut 7, "Audiobook use on-device voice" / "听书用本地语音".
/// A switch to or from the on-device voice restarts the current sentence; between cloud
/// voices the new voice follows once its audio arrives (a same-voice config buys nothing
/// again, decision 52). A cloud choice buys audio only as playback asks for it, under the
/// cloud consent.
struct SwitchVoiceIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Audiobook Switch Voice"
    static let description = IntentDescription("Reads with the primary or the next server voice, the on-device voice, or chooses automatically.")
    @available(iOS 26, *)
    static let supportedModes: IntentModes = .background
    @available(iOS 27, *)
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: "Voice")
    var voice: VoiceOption

    static var parameterSummary: some ParameterSummary {
        Summary("Use \(\.$voice)")
    }

    @Dependency private var provider: ServicesProvider

    init() {}

    init(voice: VoiceOption) {
        self.voice = voice
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let voice = voice
        let link = try await provider.perform(.switchVoice, option: voice.diagnosticOption) { services throws(IntentFailure) in
            let link = services.coordinator.snapshot.link
            await services.coordinator.setVoicePreference(voice.preference)
            return link
        }
        return .result(dialog: IntentDialog(voice.reply(link: link)))
    }
}
