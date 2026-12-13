import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator

/// PLAN 8 `GetCurrentSentence` (Shortcuts app): the text of the sentence being read, or
/// that play will start at, as a value. Only asks: it never starts playback or buys audio.
struct GetCurrentSentenceIntent: AppIntent {
    static let title: LocalizedStringResource = "Audiobook Get Current Sentence"
    static let description = IntentDescription("Gives the text of the sentence being read.")
    @available(iOS 26, *)
    static let supportedModes: IntentModes = .background
    @available(iOS 27, *)
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Dependency private var provider: ServicesProvider

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let text = try await provider.perform(.getCurrentSentence) { services throws(IntentFailure) in
            guard let text = await services.currentSentenceText() else { throw .playback(.noBookOpen) }
            return text
        }
        return .result(value: text)
    }
}
