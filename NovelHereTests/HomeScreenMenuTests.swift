import CoreModel
import Foundation
import ListeningContracts
import Storage
import Testing
import UIKit
@testable import NovelHere

/// The Home Screen icon's menu (decision 78): Continue Listening and Sleep Timer while
/// "Audiobook Continue" has a book to play, with that book's title (the active listening
/// progress, else the book read last: decision 91); nothing otherwise.
struct HomeScreenMenuTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func book(_ id: String, title: String) -> BookRecord {
        BookRecord(
            id: id, metadata: BookMetadata(title: title), format: .txt, sourceFileName: "source.txt", toc: [],
            chapterCount: 1, importedAt: start)
    }

    private var shelf: [BookRecord] {
        [book("a", title: "Alpha"), book("b", title: "天才俱乐部")]
    }

    private func saved(_ bookID: String, _ kind: PositionKind, minutes: Double) -> SavedPosition {
        SavedPosition(
            bookID: bookID, kind: kind, position: TextPosition(chapterIndex: 1, utf16Offset: 0),
            chapterTextHash: "hash", updatedAt: start.addingTimeInterval(minutes * 60))
    }

    private func menu(
        open: String? = nil, active: String? = nil, playing: Bool = false, _ positions: [String: BookPositions] = [:],
        books: [BookRecord]? = nil
    ) -> HomeScreenMenu? {
        HomeScreenMenu.make(
            openBookID: open, activeBookID: active, isPlaying: playing, positions: positions, books: books ?? shelf,
            sleepMinutes: 15)
    }

    /// An empty shelf has no actions.
    @Test func anEmptyShelfHasNoActions() {
        #expect(menu(books: []) == nil)
    }

    /// Books, but none read, listened to or open: no actions.
    @Test func booksNeverOpenedHaveNoActions() {
        #expect(menu() == nil)
    }

    /// The active listening progress is named, with the sleep timer's length, though
    /// another book keeps a newer listening position of its own.
    @Test func theActiveListeningIsNamed() {
        let positions = [
            "a": BookPositions(listening: saved("a", .listening, minutes: 10)),
            "b": BookPositions(listening: saved("b", .listening, minutes: 20)),
        ]
        #expect(menu(open: "a", active: "a", positions) == HomeScreenMenu(bookTitle: "Alpha", sleepMinutes: 15))
    }

    /// The owner's report (decision 91): Alpha paused (the active progress), 天才俱乐部 added
    /// and read, never listened to: Alpha stays named, also while 天才俱乐部 is open.
    @Test func readingAnotherBookKeepsThePausedListeningNamed() {
        let positions = [
            "a": BookPositions(
                reading: saved("a", .reading, minutes: 5), listening: saved("a", .listening, minutes: 10)),
            "b": BookPositions(reading: saved("b", .reading, minutes: 20)),
        ]
        #expect(menu(open: "a", active: "a", positions)?.bookTitle == "Alpha")
        #expect(menu(open: "b", active: "a", positions)?.bookTitle == "Alpha")
    }

    /// With no active progress (stopped, ended), the book read last is named, not the one
    /// listened to last.
    @Test func withNoActiveListeningTheBookReadLastIsNamed() {
        let positions = [
            "a": BookPositions(
                reading: saved("a", .reading, minutes: 5), listening: saved("a", .listening, minutes: 30)),
            "b": BookPositions(reading: saved("b", .reading, minutes: 20)),
        ]
        #expect(menu(open: "a", positions)?.bookTitle == "天才俱乐部")
    }

    /// A book only read, never listened to, is what Continue plays: the actions show.
    @Test func aBookOnlyReadShowsTheActions() {
        let positions = ["a": BookPositions(reading: saved("a", .reading, minutes: 10))]
        #expect(menu(positions)?.bookTitle == "Alpha")
    }

    /// A book open with no positions stored is what Continue plays.
    @Test func theOpenBookWithNoPositionsIsNamed() {
        #expect(menu(open: "b")?.bookTitle == "天才俱乐部")
    }

    /// While a book plays, it is the one named, whatever was saved later.
    @Test func thePlayingBookIsNamed() {
        let positions = [
            "a": BookPositions(listening: saved("a", .listening, minutes: 10)),
            "b": BookPositions(reading: saved("b", .reading, minutes: 20)),
        ]
        #expect(menu(open: "a", active: "a", playing: true, positions)?.bookTitle == "Alpha")
    }

    /// Positions of a deleted book are skipped, and so is an active progress of one; with
    /// nothing else, no actions.
    @Test func aDeletedBooksPositionsAreSkipped() {
        let positions = ["gone": BookPositions(reading: saved("gone", .reading, minutes: 10))]
        #expect(menu(positions) == nil)
        #expect(menu(active: "gone", positions) == nil)
    }

    /// Only listening positions and no active progress (an ended book never read, nothing
    /// open): nothing to continue.
    @Test func listeningPositionsAloneHaveNoActions() {
        let positions = ["a": BookPositions(listening: saved("a", .listening, minutes: 10))]
        #expect(menu(positions) == nil)
    }

    /// The items: Continue Listening first, then Sleep Timer, with their types and subtitles.
    @Test func theItemsAreContinueThenSleepTimer() {
        let items = HomeScreenMenu(bookTitle: "Alpha", sleepMinutes: 15).shortcutItems
        #expect(items.map(\.type) == HomeScreenAction.allCases.map(\.rawValue))
        #expect(items.first?.localizedSubtitle == "Alpha")
        #expect(items.last?.localizedSubtitle == HomeScreenMenu.sleepSubtitle(minutes: 15))
        #expect(items.allSatisfy { HomeScreenAction(rawValue: $0.type) != nil })
    }
}
