import CoreModel
import Foundation
import ListeningCoordinator
import Storage
import Testing
@testable import NovelHere

/// What "Audiobook Continue" (requests-4 decision 21) and the Home Screen menu play
/// (decision 91): the active listening progress from its listening position, whatever was
/// read since; with none, the book read last from its reading position.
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
        open: String? = nil, active: String? = nil, playing: Bool = false, _ positions: [String: BookPositions],
        books: Set<String> = ["a", "b"]
    ) throws -> ContinuePlan {
        try ContinuePlan(openBookID: open, activeBookID: active, isPlaying: playing, positions: positions, books: books)
    }

    // MARK: - The active listening progress

    /// The owner's report (decision 91): book a's listening is paused (the active progress),
    /// book b was added and read (never listened to), then a was opened again. Continue plays
    /// a from where its listening stopped, however much b or a was read since.
    @Test func theActiveListeningWinsOverAnyReading() throws {
        let positions = [
            "a": BookPositions(
                reading: saved("a", .reading, chapter: 1, minutes: 30),
                listening: saved("a", .listening, chapter: 3, offset: 120, minutes: 10)),
            "b": BookPositions(reading: saved("b", .reading, chapter: 5, offset: 40, minutes: 20)),
        ]
        let continued = try plan(open: "a", active: "a", positions)
        #expect(continued.bookID == "a")
        #expect(continued.opening == nil)
        // b read after a, a not reopened: still a.
        let readLater = [
            "a": BookPositions(listening: saved("a", .listening, chapter: 3, minutes: 10)),
            "b": BookPositions(reading: saved("b", .reading, chapter: 5, minutes: 20)),
        ]
        #expect(try plan(open: "a", active: "a", readLater).bookID == "a")
    }

    /// The active progress not open (a launch that could not open it, another book's failed
    /// play): opened at its listening position. Another book's newer listening position, left
    /// when the active one was started with Read from Here, does not count.
    @Test func theActiveProgressThatIsNotOpenIsOpenedAtItsListeningPosition() throws {
        let positions = [
            "a": BookPositions(listening: saved("a", .listening, chapter: 1, minutes: 5)),
            "b": BookPositions(listening: saved("b", .listening, chapter: 2, minutes: 15)),
        ]
        #expect(try plan(open: "b", active: "a", positions).opening == .init(bookID: "a", start: .listening))
        #expect(try plan(open: nil, active: "a", positions).opening == .init(bookID: "a", start: .listening))
        #expect(try plan(open: nil, active: "a", positions).opening?.openPosition == .resume)
    }

    /// An active progress of a book no longer on the shelf counts as none.
    @Test func anActiveBookThatIsGoneCountsAsNone() throws {
        let reading = saved("a", .reading, chapter: 2, minutes: 5)
        let continued = try plan(open: nil, active: "gone", ["a": BookPositions(reading: reading)], books: ["a"])
        #expect(continued.opening == .init(bookID: "a", start: .reading(reading.position)))
    }

    // MARK: - No active progress: the latest reading progress

    /// Nothing listened to (stopped, ended, never): the book read last, from its reading
    /// position, opened at its reading progress whatever listening position it keeps.
    @Test func withNoActiveProgressTheBookReadLastPlaysFromItsReadingPosition() throws {
        let reading = saved("b", .reading, chapter: 5, offset: 40, minutes: 20)
        let positions = [
            "a": BookPositions(
                reading: saved("a", .reading, chapter: 1, minutes: 10),
                listening: saved("a", .listening, chapter: 3, minutes: 25)),
            "b": BookPositions(reading: reading, listening: saved("b", .listening, chapter: 9, minutes: 1)),
        ]
        let continued = try plan(open: "a", positions)
        #expect(continued.bookID == "b")
        #expect(continued.opening == .init(bookID: "b", start: .reading(reading.position)))
        #expect(continued.opening?.openPosition == .readingProgress)
    }

    /// The fallback book open already is opened again at its reading progress: it may sit at
    /// a listening position of its own that is not the active one.
    @Test func theOpenBookReadLastIsOpenedAtItsReadingProgress() throws {
        let reading = saved("a", .reading, chapter: 4, offset: 12, minutes: 30)
        let continued = try plan(open: "a", [
            "a": BookPositions(reading: reading, listening: saved("a", .listening, chapter: 9, minutes: 31)),
        ])
        #expect(continued.opening == .init(bookID: "a", start: .reading(reading.position)))
    }

    /// Decision 68: after a Stop the stopped book (its reading position stamped then, its
    /// listening position gone) is the book read last, though another book keeps a newer
    /// listening position of its own.
    @Test func aStoppedBookPlaysFromItsReadingPosition() throws {
        let reading = saved("a", .reading, chapter: 4, offset: 12, minutes: 30)
        let continued = try plan(open: "a", [
            "a": BookPositions(reading: reading),
            "b": BookPositions(listening: saved("b", .listening, chapter: 1, minutes: 40)),
        ])
        #expect(continued.bookID == "a")
        #expect(continued.opening == .init(bookID: "a", start: .reading(reading.position)))
    }

    /// A position of a book no longer on the shelf is skipped.
    @Test func aDeletedBookIsSkipped() throws {
        let positions = [
            "a": BookPositions(reading: saved("a", .reading, chapter: 1, minutes: 5)),
            "gone": BookPositions(reading: saved("gone", .reading, chapter: 2, minutes: 50)),
        ]
        let continued = try plan(open: nil, positions, books: ["a"])
        #expect(continued.bookID == "a")
    }

    /// Equal dates go to the open book, then to the smaller id.
    @Test func tiesGoToTheOpenBookThenTheSmallerID() throws {
        let positions = [
            "a": BookPositions(reading: saved("a", .reading, chapter: 1, minutes: 5)),
            "b": BookPositions(reading: saved("b", .reading, chapter: 1, minutes: 5)),
        ]
        #expect(try plan(open: "b", positions).bookID == "b")
        #expect(try plan(open: nil, positions).bookID == "a")
    }

    // MARK: - Nothing stored, nothing open, already playing

    /// No reading position anywhere: the open book plays where it is, also when only
    /// listening positions are left (an ended book never read).
    @Test func withNoReadingPositionTheOpenBookPlaysWhereItIs() throws {
        let continued = try plan(open: "a", [:])
        #expect(continued.bookID == "a")
        #expect(continued.opening == nil)
        let listenedOnly = ["b": BookPositions(listening: saved("b", .listening, chapter: 0, minutes: 1))]
        #expect(try plan(open: "a", listenedOnly).opening == nil)
        // Positions only of books that are gone count as none.
        let gone = ["x": BookPositions(reading: saved("x", .reading, chapter: 0, minutes: 1))]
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
        let continued = try plan(open: "a", active: "a", playing: true, positions)
        #expect(continued.bookID == "a")
        #expect(continued.opening == nil)
    }
}
