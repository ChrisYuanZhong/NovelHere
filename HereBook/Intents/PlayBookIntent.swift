import AppIntents
import Listening
import ListeningCoordinator

/// PLAN 8 `PlayBook`: App Shortcut 1, "Audiobook continue" / "继续听书", and the Shortcuts
/// app's full form with a book and where to start (继续 / 本章开头 / 全书开头). Works from a
/// terminated app: the launch restores the book listened to last, and audio is started
/// inside the intent (PLAN 7). Returns once playback is committed.
struct PlayBookIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Continue Listening"
    static let description = IntentDescription(
        "Plays a book from where you left off, from the start of its chapter, or from the start of the book.")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: "Book", description: "Leave empty for the book you were listening to.")
    var book: BookEntity?

    @Parameter(title: "Start", default: .whereLeftOff)
    var start: PlayFromOption

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$book) from \(\.$start)")
    }

    @Dependency private var provider: ServicesProvider

    @MainActor
    func perform() async throws -> some IntentResult {
        let bookID = book?.id
        let start = start
        try await startingAudio(provider, name: "PlayBook") { services throws(IntentFailure) in
            let plan = try PlayPlan(book: bookID, start: start, openBookID: services.coordinator.snapshot.book?.bookID)
            return try await plan.run(services)
        }
        return .result()
    }
}
