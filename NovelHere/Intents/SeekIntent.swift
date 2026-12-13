import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator
import TTSPlanning

/// PLAN 8 `Seek` (Shortcuts app, for automations; numbers are fine here): N sentences,
/// paragraphs, characters, words, seconds, minutes or chapters back or forward. Landings
/// snap to a sentence start (PLAN 6.11); 0 is the start of the current sentence.
struct SeekIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Audiobook Skip"
    static let description = IntentDescription("Goes back or forward by a number of sentences, paragraphs, characters, words, seconds, minutes or chapters.")
    @available(iOS 26, *)
    static let supportedModes: IntentModes = .background
    @available(iOS 27, *)
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: "Direction", default: .back)
    var direction: SeekDirectionOption

    @Parameter(title: "Amount", default: 1, inclusiveRange: (0, 9999))
    var amount: Int

    @Parameter(title: "Unit", default: .sentences)
    var unit: SeekUnitOption

    static var parameterSummary: some ParameterSummary {
        Summary("Skip \(\.$direction) \(\.$amount) \(\.$unit)")
    }

    @Dependency private var provider: ServicesProvider

    @MainActor
    func perform() async throws -> some IntentResult {
        let request = SeekRequest(amount: max(amount, 0), unit: unit.unit, direction: direction.direction)
        _ = try await IntentFailure.quietlyIfGaveWay {
            try await provider.perform(.seek) { services throws(IntentFailure) in
                try await IntentFailure.command { () async throws(PlaybackError) in try await services.coordinator.seek(request) }
            }
        }
        return .result()
    }
}
