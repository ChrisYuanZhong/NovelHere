import AppIntents
import BookLibrary
import Listening
import ListeningContracts
import ListeningCoordinator

/// PLAN 8 `GetStatus` (Shortcuts app): the listening status as values for automations. Only
/// asks: it never starts playback or buys audio.
struct GetStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Audiobook Get Listening Status"
    static let description = IntentDescription("Gives the book, chapter, progress, time left, speed, buffered server audio and usage, for use in a shortcut.")
    @available(iOS 26, *)
    static let supportedModes: IntentModes = .background
    @available(iOS 27, *)
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Dependency private var provider: ServicesProvider

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ListeningStatusEntity> {
        let locale = intentLocale
        let status = try await provider.perform(.getStatus) { services throws(IntentFailure) in
            guard let status = await services.readingStatus() else { throw .playback(.noBookOpen) }
            let book = BookEntity(
                id: status.bookID, title: status.bookTitle, author: status.author,
                coverURL: services.library.coverImageURL(bookID: status.bookID))
            return ListeningStatusEntity(StatusSummary(status), book: book, locale: locale)
        }
        return .result(value: status)
    }
}
