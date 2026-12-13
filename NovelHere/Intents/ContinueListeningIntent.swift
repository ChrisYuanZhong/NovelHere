import AppIntents
import CoreModel
import Listening
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import OSLog

/// "Audiobook Continue" / "听书继续" (requests-4 decision 21): App Shortcut 1, with nothing
/// to choose, so "Hey Siri, Audiobook continue" works with no setup. Plays the active
/// listening progress, else the book read last from where it was read (`ContinuePlan`,
/// decision 91). Works from a terminated app: the launch reopens the active listening
/// progress, and audio is started inside the intent (PLAN 7). Returns once playback is
/// committed. To pick a book, the Shortcuts app has "Audiobook Play Book" (`PlayBookIntent`).
/// `ForegroundContinuableIntent`: `supportedModes`' `.foreground(.dynamic)` before iOS 26.
struct ContinueListeningIntent: AudioPlaybackIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Audiobook Continue"
    static let description = IntentDescription("Continues the book you're listening to, or else reads aloud from where you last read.")
    @available(iOS 26, *)
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    @available(iOS 27, *)
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Dependency private var provider: ServicesProvider

    private static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Intents")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await startingAudio(provider, intent: .continueListening) { services, retryingRefusal throws(IntentFailure) in
            let plan = try await Self.plan(services)
            return try await plan.run(services, retryingRefusal: retryingRefusal)
        }
        return .result()
    }

    /// The plan from the stored positions (the first the facade publishes, which a cold
    /// start waits for) and the shelf as stored, and what the coordinator has open and
    /// active. Reads the library's lists only, never a book's text.
    @MainActor
    static func plan(_ services: NovelHereServices) async throws(IntentFailure) -> ContinuePlan {
        var positions = services.positions().makeAsyncIterator()
        let stored = await positions.next() ?? [:]
        // An unreadable shelf is said as such, not taken for an empty one.
        guard let shelf = await services.currentBooks() else { throw .playback(.bookUnavailable(.storage)) }
        let books = Set(shelf.map(\.id))
        let snapshot = services.coordinator.snapshot
        let plan = try ContinuePlan(
            openBookID: snapshot.book?.bookID, activeBookID: snapshot.activeBookID,
            isPlaying: AppModel.isAudible(snapshot.state), positions: stored, books: books)
        logger.info("Continue: \(plan.logText, privacy: .public)")
        return plan
    }
}

extension ContinuePlan {
    /// The choice for the log: the book's id and where it starts, never book text.
    fileprivate var logText: String {
        switch opening?.start {
        case nil: "the open book \(bookID) where it is"
        case .listening?: "book \(bookID), the active listening, from its listening position"
        case .reading(let place)?: "book \(bookID) from its reading position (chapter \(place.chapterIndex))"
        }
    }
}
