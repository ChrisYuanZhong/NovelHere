import AppIntents
import Listening
import ListeningContracts

/// PLAN 8 `OpenBook` (Shortcuts app): brings NovelHere forward with the book in the reader.
/// Reading does not change what plays (PLAN 6.11): the book is opened for listening only
/// when none is open.
struct OpenBookIntent: OpenIntent {
    static let title: LocalizedStringResource = "Audiobook Open Book"
    static let description = IntentDescription("Opens a book in NovelHere's reader.")
    @available(iOS 26, *)
    static let supportedModes: IntentModes = .foreground(.immediate)
    /// `supportedModes` before iOS 26.
    static let openAppWhenRun = true
    @available(iOS 27, *)
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: "Book")
    var target: BookEntity

    @Dependency private var provider: ServicesProvider

    @MainActor
    func perform() async throws -> some IntentResult {
        let bookID = target.id
        let provider = provider
        try await provider.perform(.openBook) { _ throws(IntentFailure) in
            do throws(LaunchError) {
                try await provider.openReader(bookID: bookID)
            } catch {
                throw .launch(error)
            }
        }
        return .result()
    }
}
