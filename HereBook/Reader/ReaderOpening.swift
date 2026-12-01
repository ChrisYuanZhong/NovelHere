import CoreModel
import Foundation
import Storage

/// Where the reader opens a book (requests-5 decision 40): at its last progress, the later
/// of its reading and listening positions, so a book listened to opens at its listening
/// sentence, marked, and a book read on since opens where it was read, with 回到朗读位置 to
/// take the reader back. Pure: the reader hands in the stored positions with their dates.
nonisolated enum ReaderOpening: Equatable {
    /// At the listening sentence, following it.
    case listening
    /// At the reading position (the start, for a book with none).
    case reading

    /// How far a reading position may lie before the listening position in the same chapter
    /// and still count as the same place, in UTF-16 units: the reader saves the top of the
    /// page or screen that shows the sentence being read (it follows playback, and saves
    /// again when the app goes to the background or the reader closes), which is up to a
    /// screen of text earlier. Three thousand is more than a page holds at the smallest
    /// type. A reading position further back, in another chapter, or ahead of the listening
    /// position is a place the reader moved to.
    static let samePlaceWindow = 3_000

    /// - Parameters:
    ///   - positions: the book's positions as stored (`HereBookServices.savedPositions`).
    ///   - hasListeningPosition: the book has a listening position: stored, or the one the
    ///     open book has that is still to be written.
    ///   - isPlaying: the book is being read aloud now: the reader follows it.
    static func choose(positions: BookPositions, hasListeningPosition: Bool, isPlaying: Bool) -> ReaderOpening {
        guard hasListeningPosition else { return .reading }
        if isPlaying { return .listening }
        guard let reading = positions.reading, let listening = positions.listening else {
            // No reading position, or a listening position newer than anything stored.
            return .listening
        }
        guard reading.updatedAt > listening.updatedAt,
            !isSamePlace(reading: reading.position, listening: listening.position)
        else { return .listening }
        return .reading
    }

    /// The reader shows where listening stopped: the same chapter, not past the listening
    /// position, and at most `samePlaceWindow` before it.
    static func isSamePlace(reading: TextPosition, listening: TextPosition) -> Bool {
        guard reading.chapterIndex == listening.chapterIndex else { return false }
        let behind = listening.utf16Offset - reading.utf16Offset
        return (0...samePlaceWindow).contains(behind)
    }
}
