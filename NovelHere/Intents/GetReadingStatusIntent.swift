import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator

/// PLAN 8 `GetReadingStatus`: App Shortcut 6, "Audiobook where am I" / "听书读到哪了". Says
/// the book, chapter, progress and time left (and, with a cloud voice, the buffer and this
/// month's usage) in one short sentence. Only asks: it never starts playback or buys audio.
struct GetReadingStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Audiobook Where Am I"
    static let description = IntentDescription("Tells you the book and chapter you're listening to, how far you are, and the time left in the chapter.")
    @available(iOS 26, *)
    static let supportedModes: IntentModes = .background
    @available(iOS 27, *)
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Dependency private var provider: ServicesProvider

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let summary = try await provider.perform(.getReadingStatus) { services throws(IntentFailure) in
            guard let status = await services.readingStatus() else { throw .playback(.noBookOpen) }
            return StatusSummary(status)
        }
        return .result(dialog: IntentDialog(summary.sentence(in: intentLocale)))
    }
}
