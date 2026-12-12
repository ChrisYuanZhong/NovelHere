import Foundation
import TTSPlanning

/// Where the user's replacement rules come from (PLAN 6.10).
///
/// Implemented in the app by an adapter over `Storage.ReplacementRuleRepository` (in the
/// `Listening` facade) and by in-memory fakes in tests. Called by `BookLibrary` when it
/// serves a chapter, shown (`shownChapter`, `displayChapter`) or prepared (`chapter`),
/// before any rules were loaded, and once by every `rulesChanged`.
///
/// Invariant: returns every rule, enabled or not, global or per book, in the user's order;
/// the library keeps the ones `TextReplacer(rules:bookID:)` (text rules, decision 121) and
/// `TTSTextPipeline(rules:bookID:)` (pronunciation rules) keep.
public protocol ReplacementRuleSource: Sendable {
    func replacementRules() async throws -> [ReplacementRule]
}

/// Removes everything stored for a book's audio: the first step of deleting a book (see
/// `BookCatalog`, "Order of deleting a book").
///
/// Implemented in the app by an adapter over `AudioStore.removeBook` (in the `Listening`
/// facade) and by fakes in tests. Called by `BookLibrary.deleteBook` only, before any row
/// or file of the book is touched.
///
/// Invariant: when it returns, the book has no audio row and no audio file, and readers of
/// its pieces have been told (`PieceReadError.removed`). When it throws, the library
/// deletes nothing.
public protocol BookAudioRemoving: Sendable {
    func removeAudio(ofBook bookID: String) async throws
}
