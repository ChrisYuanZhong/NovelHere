import AppIntents
import BookLibrary
import Foundation
import Listening
import ListeningContracts
import ListeningCoordinator
import ListeningShared

/// The books for a book parameter: the whole shelf, the book open for listening first (the
/// "current book"), and search by title or author. It reads the library's list only, never
/// a book's text, so a cold start does not parse anything (PLAN 8).
///
/// No default value is offered: the Shortcuts app would write it into the action, and a
/// `PlayBook` left empty is meant to play whatever book is current when it runs.
struct BookQuery: EntityStringQuery {
    @available(iOS 27, *)
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Dependency private var provider: ServicesProvider

    @MainActor
    func entities(for identifiers: [BookEntity.ID]) async throws -> [BookEntity] {
        let shelf = try await shelf(only: Set(identifiers))
        return identifiers.compactMap { id in shelf.first { $0.id == id } }
    }

    @MainActor
    func entities(matching string: String) async throws -> [BookEntity] {
        try await shelf().filter { $0.matches(string) }
    }

    @MainActor
    func suggestedEntities() async throws -> [BookEntity] {
        try await shelf()
    }

    /// The library, most recently imported first, with the book open for listening moved to
    /// the top; only the books `only` names when it is given.
    @MainActor
    private func shelf(only identifiers: Set<String>? = nil) async throws(IntentFailure) -> [BookEntity] {
        let services = try await provider.services()
        // An unreadable shelf is said as such, not offered as an empty one.
        guard var records = await services.currentBooks() else { throw .playback(.bookUnavailable(.storage)) }
        if let identifiers { records = records.filter { identifiers.contains($0.id) } }
        let covers = await Self.coverURLs(of: records.map(\.id), library: services.library)
        let entities = records.map { BookEntity($0, coverURL: covers[$0.id]) }
        return Self.currentFirst(entities, current: services.coordinator.snapshot.book?.bookID)
    }

    /// Off the main actor: each book's cover is found by listing its directory.
    @concurrent
    private nonisolated static func coverURLs(of bookIDs: [String], library: BookLibrary) async -> [String: URL] {
        var covers: [String: URL] = [:]
        for id in bookIDs { covers[id] = library.coverImageURL(bookID: id) }
        return covers
    }

    static func currentFirst(_ books: [BookEntity], current: String?) -> [BookEntity] {
        guard let current, let index = books.firstIndex(where: { $0.id == current }) else { return books }
        var books = books
        books.insert(books.remove(at: index), at: 0)
        return books
    }
}
