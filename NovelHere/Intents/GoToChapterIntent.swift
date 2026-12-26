import AppIntents
import CoreModel
import Listening
import ListeningContracts
import ListeningCoordinator

/// PLAN 8 `GoToChapter` (Shortcuts app): a chapter picked from the open book, or a chapter
/// number, the one in the chapter's title (`ChapterNaming`). Keeps playing if it was.
struct GoToChapterIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Audiobook Go to Chapter"
    static let description = IntentDescription("Goes to the start of a chapter, picked by name or by number.")
    @available(iOS 26, *)
    static let supportedModes: IntentModes = .background
    @available(iOS 27, *)
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: "Chapter")
    var chapter: ChapterEntity?

    @Parameter(
        title: "Chapter Number",
        description: "The number in the chapter's title, such as 3 for “第3章” or “Chapter 3”. Used when no chapter is picked.",
        inclusiveRange: (1, 99_999))
    var number: Int?

    static var parameterSummary: some ParameterSummary {
        Summary("Go to \(\.$chapter)") {
            \.$number
        }
    }

    @Dependency private var provider: ServicesProvider

    @MainActor
    func perform() async throws -> some IntentResult {
        let offset = chapter?.offset ?? 0
        let chapter = chapter.map { (bookID: $0.bookID, index: $0.index) }
        let number = number
        // Nil when the move gave way to a later command of the listener's: done, nothing said.
        let found = try await IntentFailure.quietlyIfGaveWay {
            try await provider.perform(.goToChapter) { services throws(IntentFailure) -> ChapterTarget? in
                // The titles are read only for a number: an entity names its chapter itself.
                var entries: [TOCEntry] = []
                if chapter == nil, number != nil { entries = try await ChapterTarget.entries(ofOpenBookIn: services) }
                guard var target = try ChapterTarget(
                    chapter: chapter, number: number, openBookID: services.coordinator.snapshot.book?.bookID,
                    openBookTitles: entries.map(\.title))
                else { return nil }
                if chapter == nil {
                    let entry = entries[target.index]
                    target.index = entry.chapterIndex
                    target.offset = entry.utf16Offset
                } else {
                    target.offset = offset
                }
                try await target.go(services)
                return target
            }
        }
        if case .some(.none) = found { throw $chapter.needsValueError("Which chapter?") }
        return .result()
    }
}
