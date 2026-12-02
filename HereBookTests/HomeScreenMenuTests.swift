import CoreModel
import Foundation
import ListeningContracts
import Storage
import Testing
import UIKit
@testable import HereBook

/// The Home Screen icon's menu (decision 77): Continue Listening and Sleep Timer while
/// "Audiobook Continue" has a book to play, with that book's title; nothing otherwise.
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
        open: String? = nil, playing: Bool = false, _ positions: [String: BookPositions] = [:],
        books: [BookRecord]? = nil
    ) -> HomeScreenMenu? {
        HomeScreenMenu.make(
            openBookID: open, isPlaying: playing, positions: positions, books: books ?? shelf, sleepMinutes: 15)
    }

    /// An empty shelf has no actions.
    @Test func anEmptyShelfHasNoActions() {
        #expect(menu(books: []) == nil)
    }

    /// Books, but none read, listened to or open: no actions.
    @Test func booksNeverOpenedHaveNoActions() {
        #expect(menu() == nil)
    }

    /// The book listened to last is named, with the sleep timer's length.
    @Test func theBookListenedToLastIsNamed() {
        let positions = [
            "a": BookPositions(listening: saved("a", .listening, minutes: 10)),
            "b": BookPositions(listening: saved("b", .listening, minutes: 20)),
        ]
        #expect(menu(positions) == HomeScreenMenu(bookTitle: "天才俱乐部", sleepMinutes: 15))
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
        #expect(menu(open: "a", playing: true, positions)?.bookTitle == "Alpha")
    }

    /// Positions of a deleted book are skipped; with nothing else, no actions.
    @Test func aDeletedBooksPositionsAreSkipped() {
        let positions = ["gone": BookPositions(listening: saved("gone", .listening, minutes: 10))]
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
