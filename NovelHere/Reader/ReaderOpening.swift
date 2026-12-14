import CoreGraphics
import CoreModel
import Foundation
import ListeningCoordinator
import ReaderLayout
import Storage

/// Where the reader opens a book (decision 68: "if there is a listening progress, prioritize
/// the listening progress … if there isn't a listening progress, opening the book opens to the
/// reading progress instead"): at its listening sentence whenever it has one, wherever it was
/// read since, marked (paused) or followed (heard); else at its reading position, nothing
/// marked. Decision 40's comparison (`LastProgress`) now decides only the reading progress the
/// reader keeps while it opens at a paused sentence. Pure: the reader hands in the stored
/// positions with their dates.
nonisolated enum ReaderOpening: Equatable {
    /// At the listening sentence, following it; `keeping`: the reading progress to keep
    /// (`ReadingProgressKeeper`) when the book was read past or elsewhere since listening;
    /// nil when the listening sentence is the last progress.
    case listening(keeping: TextPosition?)
    /// At the reading position (the start, for a book with none).
    case reading

    /// - Parameters:
    ///   - hasListeningPosition: the book has a listening position: stored, or the one the
    ///     open book has that is still to be written.
    ///   - isAudible: the book is being read aloud now: the reader follows it.
    ///   - positions: the book's positions as stored (`NovelHereServices.savedPositions`).
    ///   - resolvedReading: the reading position found again (`readingPosition`).
    static func choose(
        hasListeningPosition: Bool, isAudible: Bool, positions: BookPositions, resolvedReading: TextPosition?
    ) -> ReaderOpening {
        if isAudible { return .listening(keeping: nil) }
        guard hasListeningPosition else { return .reading }
        guard let listening = positions.listening else { return .listening(keeping: nil) }
        let last = LastProgress.choose(
            reading: positions.reading?.position, readingSavedAt: positions.reading?.updatedAt,
            listening: listening.position, listeningSavedAt: listening.updatedAt)
        return .listening(keeping: last == .reading ? resolvedReading : nil)
    }
}

extension ReaderOpening {
    /// Use the same engines as the surface, stopping as soon as a swipe can move.
    static func exceedsScreen(_ text: ChapterText, in spec: PageSpec, scrolling: Bool) async -> Bool {
        if scrolling {
            for await column in await ColumnLayoutEngine().layout(text, in: spec, around: 0) {
                if column.bottom - column.top > spec.textRect.height { return true }
            }
        } else {
            for await pages in await PageLayoutEngine().layout(text, in: spec, around: 0) {
                if pages.pages.count > 1 { return true }
            }
        }
        return false
    }
}
