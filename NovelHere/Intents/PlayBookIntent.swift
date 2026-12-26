import AppIntents
import Listening
import ListeningContracts
import ListeningCoordinator

/// PLAN 8 `PlayBook`, "Audiobook Play Book" / "听书播放图书": the Shortcuts app's action
/// with a book and where to start (继续 / 本章开头 / 全书开头). App Shortcut 1 is "Audiobook
/// Continue" (`ContinueListeningIntent`, requests-4 decision 21), which has nothing to pick.
/// Works from a terminated app: the launch restores the book listened to last, and audio
/// is started inside the intent (PLAN 7). Returns once playback is committed.
/// `ForegroundContinuableIntent`: `supportedModes`' `.foreground(.dynamic)` before iOS 26.
struct PlayBookIntent: AudioPlaybackIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Audiobook Play Book"
    static let description = IntentDescription(
        "Plays a book from where you left off, from the start of its chapter, or from the start of the book.")
    @available(iOS 26, *)
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    @available(iOS 27, *)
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
        try await startingAudio(provider, intent: .playBook) { services, retryingRefusal throws(IntentFailure) in
            let plan: PlayPlan
            if let bookID {
                plan = PlayPlan(book: bookID, start: start, openBookID: services.coordinator.snapshot.book?.bookID)
            } else {
                let progress = try await ContinueListeningIntent.plan(services)
                plan = PlayPlan(progress: progress, start: start)
            }
            return try await plan.run(services, retryingRefusal: retryingRefusal)
        }
        return .result()
    }
}
