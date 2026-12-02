import CoreModel
import Foundation

/// Which of a book's two positions is its last progress (decision 40's comparison, kept for
/// what it decides under decision 68): the listening position, unless the reading position
/// was saved after it somewhere else (not the same place: the same chapter, 0…3,000 UTF-16
/// units before it). Decides the reading progress a reader keeps when it opens at a paused
/// sentence, and Stop's reading write with no reader showing the book. Pure.
public enum LastProgress: Equatable, Sendable {
    case listening, reading

    /// How far a reading position may lie before the listening position in the same chapter
    /// and still count as the same place, in UTF-16 units: the reader saves the top of the
    /// page or screen that shows the sentence being read (it follows playback), which is up
    /// to a screen of text earlier. Three thousand is more than a page holds at the smallest
    /// type. A reading position further back, in another chapter, or ahead of the listening
    /// position is a place the reader moved to.
    public static let samePlaceWindow = 3_000

    /// - Parameters:
    ///   - reading: the reading position, nil when the book has none.
    ///   - listeningSavedAt: nil when the listening position is not written yet (newer than
    ///     anything stored).
    public static func choose(
        reading: TextPosition?, readingSavedAt: Date?, listening: TextPosition, listeningSavedAt: Date?
    ) -> LastProgress {
        guard let reading, let readingSavedAt, let listeningSavedAt else { return .listening }
        guard readingSavedAt > listeningSavedAt, !isSamePlace(reading: reading, listening: listening) else {
            return .listening
        }
        return .reading
    }

    /// The reader shows where listening stopped: the same chapter, not past the listening
    /// position, and at most `samePlaceWindow` before it.
    public static func isSamePlace(reading: TextPosition, listening: TextPosition) -> Bool {
        guard reading.chapterIndex == listening.chapterIndex else { return false }
        let behind = listening.utf16Offset - reading.utf16Offset
        return (0...samePlaceWindow).contains(behind)
    }
}
