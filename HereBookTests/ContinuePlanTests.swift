import CoreModel
import Foundation
import ListeningCoordinator
import Storage
import Testing
@testable import HereBook

/// What "Audiobook Continue" (requests-4 decision 21) plays: the book read or listened to
/// last, from the later of its two places.
struct ContinuePlanTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func at(_ minutes: Double) -> Date {
        start.addingTimeInterval(minutes * 60)
    }

    private func saved(
        _ bookID: String, _ kind: PositionKind, chapter: Int, offset: Int = 0, minutes: Double
    ) -> SavedPosition {
        SavedPosition(
            bookID: bookID, kind: kind, position: TextPosition(chapterIndex: chapter, utf16Offset: offset),
            chapterTextHash: "hash", updatedAt: at(minutes))
    }

    private func plan(
        open: String? = nil, playing: Bool = false, _ positions: [String: BookPositions],
        books: Set<String> = ["a", "b"]
    ) throws -> ContinuePlan {
        try ContinuePlan(openBookID: open, isPlaying: playing, positions: positions, books: books)
    }

    // MARK: - The book

    /// Book b was read after book a was listened to: b plays, from where it was read.
    @Test func theLatestOfReadingOrListeningAcrossTwoBooksWins() throws {
        let positions = [
            "a": BookPositions(listening: saved("a", .listening, chapter: 3, offset: 120, minutes: 10)),
            "b": BookPositions(reading: saved("b", .reading, chapter: 5, offset: 40, minutes: 20)),
        ]
        let continued = try plan(open: "a", positions)
        #expect(continued.bookID == "b")
        #expect(continued.opening == .init(bookID: "b", start: .reading(TextPosition(chapterIndex: 5, utf16Offset: 40))))
    }

    /// Listening to book a after reading book b: a plays where it is, nothing is opened.
    @Test func listeningLastToTheOpenBookPlaysItWhereItIs() throws {
        let positions = [
            "a": BookPositions(listening: saved("a", .listening, chapter: 3, minutes: 30)),
            "b": BookPositions(reading: saved("b", .reading, chapter: 5, minutes: 20)),
        ]
        let continued = try plan(open: "a", positions)
        #expect(continued.bookID == "a")
        #expect(continued.opening == nil)
    }

    /// The book listened to last is not the open one (another was opened since, then left):
    /// it is opened at its listening position.
    @Test func aBookThatIsNotOpenIsOpenedAtItsListeningPosition() throws {
        let positions = [
            "a": BookPositions(listening: saved("a", .listening, chapter: 1, minutes: 5)),
            "b": BookPositions(listening: saved("b", .listening, chapter: 2, minutes: 15)),
        ]
        let continued = try plan(open: "a", positions)
        #expect(continued.opening == .init(bookID: "b", start: .listening))
        let cold = try plan(open: nil, positions)
        #expect(cold.opening == .init(bookID: "b", start: .listening))
    }

    /// A position of a book no longer on the shelf is skipped.
    @Test func aDeletedBookIsSkipped() throws {
        let positions = [
            "a": BookPositions(listening: saved("a", .listening, chapter: 1, minutes: 5)),
            "gone": BookPositions(reading: saved("gone", .reading, chapter: 2, minutes: 50)),
        ]
        let continued = try plan(open: nil, positions, books: ["a"])
        #expect(continued.bookID == "a")
        #expect(continued.opening == .init(bookID: "a", start: .listening))
    }

    /// Equal dates go to the open book, then to the smaller id.
    @Test func tiesGoToTheOpenBookThenTheSmallerID() throws {
        let positions = [
            "a": BookPositions(listening: saved("a", .listening, chapter: 1, minutes: 5)),
            "b": BookPositions(listening: saved("b", .listening, chapter: 1, minutes: 5)),
        ]
        #expect(try plan(open: "b", positions).bookID == "b")
        #expect(try plan(open: nil, positions).bookID == "a")
    }

    // MARK: - The place in the book

    /// The same book with a reading position saved later, past where listening stopped:
    /// it starts where the reader is.
    @Test func theSameBookWithALaterReadingPositionGivesTheText() throws {
        let reading = saved("a", .reading, chapter: 4, offset: 900, minutes: 12)
        let positions = [
            "a": BookPositions(reading: reading, listening: saved("a", .listening, chapter: 4, offset: 100, minutes: 10))
        ]
        let continued = try plan(open: "a", positions)
        #expect(continued.opening == .init(bookID: "a", start: .reading(reading.position)))
    }

    @Test func aLaterReadingPositionInAnotherChapterGivesTheText() throws {
        let reading = saved("a", .reading, chapter: 2, offset: 5_000, minutes: 12)
        let positions = [
            "a": BookPositions(reading: reading, listening: saved("a", .listening, chapter: 4, offset: 100, minutes: 10))
        ]
        #expect(try plan(open: "a", positions).opening == .init(bookID: "a", start: .reading(reading.position)))
    }

    /// The reader followed playback and saved the top of its page when the app went to the
    /// background: that is where listening stopped, so listening resumes at its sentence.
    @Test func aLaterReadingPositionOnTheSamePageIsTheListeningPlace() throws {
        let positions = [
            "a": BookPositions(
                reading: saved("a", .reading, chapter: 4, offset: 700, minutes: 12),
                listening: saved("a", .listening, chapter: 4, offset: 1_300, minutes: 10))
        ]
        #expect(try plan(open: "a", positions).opening == nil)
        #expect(try plan(open: nil, positions).opening == .init(bookID: "a", start: .listening))
    }

    /// Paged back further than a screen holds: the reader's place counts.
    @Test func aLaterReadingPositionFarBehindGivesTheText() throws {
        let reading = saved("a", .reading, chapter: 4, offset: 100, minutes: 12)
        let positions = [
            "a": BookPositions(
                reading: reading,
                listening: saved("a", .listening, chapter: 4, offset: 100 + ContinuePlan.samePlaceWindow + 1, minutes: 10))
        ]
        #expect(try plan(open: "a", positions).opening == .init(bookID: "a", start: .reading(reading.position)))
    }

    /// A reading position older than the listening one does not count.
    @Test func anEarlierReadingPositionIsIgnored() throws {
        let positions = [
            "a": BookPositions(
                reading: saved("a", .reading, chapter: 9, minutes: 5),
                listening: saved("a", .listening, chapter: 4, minutes: 10))
        ]
        #expect(try plan(open: "a", positions).opening == nil)
    }

    /// A book only read, never listened to, starts where it was read.
    @Test func aBookOnlyReadStartsAtItsReadingPosition() throws {
        let reading = saved("b", .reading, chapter: 7, offset: 33, minutes: 1)
        let continued = try plan(open: nil, ["b": BookPositions(reading: reading)])
        #expect(continued.opening == .init(bookID: "b", start: .reading(reading.position)))
    }

    // MARK: - Nothing stored, nothing open, already playing

    @Test func withNoPositionsTheOpenBookPlaysWhereItIs() throws {
        let continued = try plan(open: "a", [:])
        #expect(continued.bookID == "a")
        #expect(continued.opening == nil)
        // Positions only of books that are gone count as none.
        let gone = ["x": BookPositions(listening: saved("x", .listening, chapter: 0, minutes: 1))]
        #expect(try plan(open: "a", gone).opening == nil)
    }

    /// Nothing to continue: Siri says to open a book.
    @Test func noBookIsAnError() {
        #expect(throws: IntentFailure.playback(.noBookOpen)) {
            try plan(open: nil, [:])
        }
        #expect(throws: IntentFailure.playback(.noBookOpen)) {
            try plan(open: nil, ["x": BookPositions(reading: saved("x", .reading, chapter: 0, minutes: 1))], books: [])
        }
    }

    /// While audio plays, "continue" keeps playing it, even if another book was paged in
    /// the reader a moment ago.
    @Test func whilePlayingNothingMoves() throws {
        let positions = [
            "a": BookPositions(listening: saved("a", .listening, chapter: 1, minutes: 10)),
            "b": BookPositions(reading: saved("b", .reading, chapter: 3, minutes: 11)),
        ]
        let continued = try plan(open: "a", playing: true, positions)
        #expect(continued.bookID == "a")
        #expect(continued.opening == nil)
    }
}
