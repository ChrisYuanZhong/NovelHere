import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning
@testable import Storage

/// What the UI watches: each stream gives the value now and again after a change. Every
/// stream is tested on a file as well as in memory: the app's database is a pool of
/// connections, where an observation is fed in another way than on a single connection.
@Suite struct ObservationTests {
    @Test(arguments: Backing.allCases)
    func theBookListIsObserved(_ backing: Backing) async throws {
        try await withDatabase(backing) { database, _ in
            let observed = Observed(database.books.observeBooks())
            #expect(await observed.settles { $0.isEmpty })

            let first = Sample.book(id: "book-1", importedAt: Sample.now)
            try database.books.insert(first.book, chapters: first.chapters)
            #expect(await observed.settles { $0 == [first.book] })

            let second = Sample.book(id: "book-2", importedAt: Sample.now.addingTimeInterval(1))
            try database.books.insert(second.book, chapters: second.chapters)
            #expect(await observed.settles { $0 == [second.book, first.book] })

            try database.books.deleteBook(id: "book-1")
            #expect(await observed.settles { $0 == [second.book] })
        }
    }

    @Test(arguments: Backing.allCases)
    func theImportDatesAreObserved(_ backing: Backing) async throws {
        try await withDatabase(backing) { database, _ in
            let observed = Observed(database.books.observeImportDates())
            #expect(await observed.settles { $0.isEmpty })

            var sample = Sample.book(id: "book-1", importedAt: Sample.now)
            try database.books.insert(sample.book, chapters: sample.chapters)
            #expect(await observed.settles { $0 == ["book-1": Sample.now] })

            sample.book.importedAt = Sample.now.addingTimeInterval(1)
            try database.books.replaceContents(of: sample.book, chapters: sample.chapters)
            #expect(await observed.settles { $0 == ["book-1": Sample.now.addingTimeInterval(1)] })

            try database.books.deleteBook(id: "book-1")
            #expect(await observed.settles { $0.isEmpty })
        }
    }

    @Test(arguments: Backing.allCases)
    func aBooksChaptersAreObserved(_ backing: Backing) async throws {
        try await withDatabase(backing) { database, _ in
            let observed = Observed(database.books.observeChapters(bookID: "book-1"))
            #expect(await observed.settles { $0.isEmpty })

            let sample = Sample.book()
            try database.books.insert(sample.book, chapters: sample.chapters)
            #expect(await observed.settles { $0 == sample.chapters })

            let shorter = Sample.book(chapterCount: 1)
            try database.books.replaceContents(of: shorter.book, chapters: shorter.chapters)
            #expect(await observed.settles { $0 == shorter.chapters })
        }
    }

    @Test(arguments: Backing.allCases)
    func aBooksPositionsAreObserved(_ backing: Backing) async throws {
        try await withDatabase(backing) { database, dates in
            let sample = Sample.book()
            try database.books.insert(sample.book, chapters: sample.chapters)
            let observed = Observed(database.positions.observe(bookID: "book-1"))
            let recent = Observed(database.positions.observeRecent(.listening, limit: 5))
            #expect(await observed.settles { $0 == BookPositions() })

            let listening = try await database.positions.save(
                TextPosition(chapterIndex: 1, utf16Offset: 4), kind: .listening, bookID: "book-1", chapterTextHash: "h")
            #expect(await observed.settles { $0 == BookPositions(listening: listening) })
            #expect(await recent.settles { $0 == [listening] })

            dates.advance(by: 2)
            let reading = try await database.positions.save(
                TextPosition(chapterIndex: 2), kind: .reading, bookID: "book-1", chapterTextHash: "h")
            #expect(await observed.settles { $0 == BookPositions(reading: reading, listening: listening) })
        }
    }

    @Test(arguments: Backing.allCases)
    func theConfigListIsObserved(_ backing: Backing) async throws {
        try await withDatabase(backing) { database, _ in
            let observed = Observed(database.cloudConfigs.observe())
            #expect(await observed.settles { $0.isEmpty })

            try await database.cloudConfigs.insert(CloudConfigTests.imported(id: "a"))
            try await database.cloudConfigs.insert(CloudConfigTests.imported(id: "b"))
            #expect(await observed.settles { $0.map(\.id) == ["a", "b"] })

            try await database.cloudConfigs.reorder(["b"])
            #expect(await observed.settles { $0.map(\.id) == ["b", "a"] })

            try await database.cloudConfigs.markSucceeded(id: "a")
            #expect(await observed.settles { $0.last?.hasSucceededBefore == true })
        }
    }

    @Test(arguments: Backing.allCases)
    func aSettingIsObserved(_ backing: Backing) async throws {
        try await withDatabase(backing) { database, _ in
            let observed = Observed(database.settings.observe(ListeningSettings.playbackRate))
            #expect(await observed.settles { $0 == 1.0 })

            try await database.settings.set(2.0, for: ListeningSettings.playbackRate)
            #expect(await observed.settles { $0 == 2.0 })

            // Another setting changing is not a new value of this one.
            try await database.settings.set(false, for: ListeningSettings.downloadsOnWiFiOnly)
            try await database.settings.reset(ListeningSettings.playbackRate)
            #expect(await observed.settles { $0 == 1.0 })
            #expect(observed.all == [1.0, 2.0, 1.0])
        }
    }

    @Test(arguments: Backing.allCases)
    func bookmarksRulesAndDownloadsAreObserved(_ backing: Backing) async throws {
        try await withDatabase(backing) { database, _ in
            let sample = Sample.book()
            try database.books.insert(sample.book, chapters: sample.chapters)
            let bookmarks = Observed(database.bookmarks.observe(bookID: "book-1"))
            let rules = Observed(database.replacementRules.observe())
            let downloads = Observed(database.downloads.observe())

            let bookmark = Bookmark(
                bookID: "book-1", position: TextPosition(chapterIndex: 0, utf16Offset: 4), chapterTextHash: "h",
                createdAt: Sample.now)
            try await database.bookmarks.save(bookmark)
            let rule = ReplacementRule(pattern: "a", replacement: "b")
            try await database.replacementRules.save(rule)
            let download = try await database.downloads.create(
                download: DownloadRepositoryTests.download(), startingVoice: DownloadRepositoryTests.voice())

            #expect(await bookmarks.settles { $0 == [bookmark] })
            #expect(await rules.settles { $0 == [rule] })
            #expect(await downloads.settles { $0 == [download] })

            // A voice added is a change of the download.
            let added = try await database.downloads.addVoice(
                DownloadRepositoryTests.voice(DownloadRepositoryTests.failover), to: download.id)
            #expect(await downloads.settles { $0.first?.voices.last == added })
        }
    }

    @Test(arguments: Backing.allCases)
    func theSizeOfTheDiagnosticsLogIsObserved(_ backing: Backing) async throws {
        try await withDatabase(backing) { database, _ in
            // The line of the migration is there from the start.
            let observed = Observed(database.diagnostics.observeCount())
            #expect(await observed.settles { $0 == 1 })

            database.diagnostics.record(.playback(PlaybackDiagnostic(.endOfBook)))
            database.diagnostics.record(.playback(PlaybackDiagnostic(.endOfBook)))
            #expect(await observed.settles { $0 == 3 })

            try await database.diagnostics.removeAll()
            #expect(await observed.settles { $0 == 0 })
        }
    }

    @Test(arguments: Backing.allCases)
    func aStreamEndsWhenItsReaderIsCanceled(_ backing: Backing) async throws {
        try await withDatabase(backing) { database, _ in
            let ended = Flag()
            let reader = Task {
                for await _ in database.books.observeBooks() {}
                ended.set()
            }
            reader.cancel()
            #expect(await eventually { ended.isSet })
        }
    }
}
