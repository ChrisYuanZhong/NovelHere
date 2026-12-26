import CoreModel
import AppIntents
import BookLibrary
import Foundation
import Listening
import ListeningCoordinator
import ListeningShared

/// The chapters for a chapter parameter: those of the book open for listening, searchable
/// by title or number. Reads the book's outline only (titles and lengths), not its text.
struct ChapterQuery: EntityStringQuery {
    @available(iOS 27, *)
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Dependency private var provider: ServicesProvider

    @MainActor
    func entities(for identifiers: [ChapterEntity.ID]) async throws -> [ChapterEntity] {
        let services = try await provider.services()
        var outlines: [String: [ChapterEntity]] = [:]
        var found: [ChapterEntity] = []
        for id in identifiers {
            guard let place = ChapterEntity.place(of: id) else { continue }
            if outlines[place.bookID] == nil {
                outlines[place.bookID] = try await Self.chapters(of: place.bookID, in: services)
            }
            if let chapter = outlines[place.bookID]?.first(where: { $0.index == place.index && $0.offset == place.offset }) {
                found.append(chapter)
            }
        }
        return found
    }

    @MainActor
    func entities(matching string: String) async throws -> [ChapterEntity] {
        try await openBookChapters().filter { $0.matches(string) }
    }

    @MainActor
    func suggestedEntities() async throws -> [ChapterEntity] {
        try await openBookChapters()
    }

    @MainActor
    private func openBookChapters() async throws(IntentFailure) -> [ChapterEntity] {
        let services = try await provider.services()
        guard let bookID = services.coordinator.snapshot.book?.bookID else { return [] }
        return try await Self.chapters(of: bookID, in: services)
    }

    /// Every chapter of a book; none when the book is gone or its outline cannot be read.
    /// A library database that cannot be read is said as such, not taken for no chapters.
    @MainActor
    private static func chapters(
        of bookID: String, in services: NovelHereServices
    ) async throws(IntentFailure) -> [ChapterEntity] {
        let outline: BookOutline
        do throws(BookTextError) {
            outline = try await services.library.outline(bookID: bookID)
        } catch .storage {
            throw .playback(.bookUnavailable(.storage))
        } catch {
            return []
        }
        if let navigation = outline.pdfNavigation {
            return navigation.entries.compactMap { entry in
                guard outline.chapters.indices.contains(entry.chapterIndex) else { return nil }
                var chapter = outline.chapters[entry.chapterIndex]
                chapter.title = entry.title
                return ChapterEntity(bookID: bookID, chapter: chapter, offset: entry.utf16Offset)
            }
        }
        return outline.chapters.map { ChapterEntity(bookID: bookID, chapter: $0) }
    }
}
