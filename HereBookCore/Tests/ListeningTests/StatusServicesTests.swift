import BookLibrary
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import Testing
import TTSControl
import TTSPlanning
@testable import Listening
@testable import ListeningCoordinator

/// PLAN 8 through the facade: the stored step settings steer `Navigate` and the coordinator,
/// `readingStatus` and `currentSentenceText` say where listening is; and Now Playing's cover
/// is looked up once per book.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct StatusServicesTests {
    @Test func theStoredStepsSteerNavigation() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .chapter(1))
        await rig.settle()
        #expect(rig.services.coordinator.preferences.steps == StepSettings())

        // Siri's step moves Siri (`navigate`); the buttons' 30 s stays theirs (requests-9).
        let steps = StepSettings(siriSkip: SkipStep(amount: 2, unit: .sentence))
        try await rig.services.update(ListeningSettings.steps, to: steps)
        #expect(rig.services.coordinator.preferences.steps == steps)
        var values = rig.services.settings().makeAsyncIterator()
        #expect(await values.next(isolation: #isolation)?.steps == steps)

        try await rig.services.navigate(.goForward)
        await rig.settle()
        #expect(rig.snapshot.sentence?.sentenceIndex == 2)
        try await rig.services.navigate(.lastChapter)
        await rig.settle()
        #expect(rig.snapshot.chapterIndex == 0)
        #expect(rig.snapshot.sentence?.sentenceIndex == 0)

        // The next launch plays with them.
        let next = rig.relaunched()
        try await next.launch()
        #expect(next.services.coordinator.preferences.steps == steps)
    }

    @Test func theStatusSaysWhereListeningIs() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        #expect(await rig.services.readingStatus() == nil)
        #expect(await rig.services.currentSentenceText() == nil)
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .chapter(1))
        await rig.settle()

        let status = try #require(await rig.services.readingStatus())
        let outline = try await rig.services.library.outline(bookID: book.id)
        let total = outline.chapters.reduce(0) { $0 + $1.utf16Length }
        #expect(status.bookID == book.id)
        #expect(status.bookTitle == book.metadata.title)
        #expect(status.chapterIndex == 1)
        #expect(status.chapterCount == outline.chapters.count)
        #expect(status.chapterTitle == outline.chapters[1].title)
        #expect(status.bookProgress == Double(outline.chapters[0].utf16Length) / Double(total))
        #expect(status.chapterSecondsLeft > 0)
        #expect(status.bookSecondsLeft > status.chapterSecondsLeft)
        #expect(status.state == .paused)
        #expect(status.rate == PlaybackRate.normal)
        // No config: no meter.
        #expect(status.usage == nil)

        let chapter = try await rig.chapter(1, of: book.id)
        let first = chapter.sentences[0].sentence.range
        let text = String(decoding: Array(chapter.text.utf16)[first], as: UTF16.self)
        #expect(await rig.services.currentSentenceText() == text)
    }

    @Test func theStatusCarriesTheMeterOfTheKeyInUse() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let ids = try await rig.importConfig()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        await rig.settle()
        let status = try #require(await rig.services.readingStatus())
        let meter = try #require(status.usage)
        #expect(meter.configIDs == ids)
        #expect(meter.totals == UsageTotals())
        #expect(meter.monthlyAllowance == 500_000)
    }

    // MARK: - Now Playing's cover

    /// A book's cover found is kept while the same book is published: a file added later
    /// that would sort first is not seen. When the cover found is gone, it is looked up
    /// again; another book is looked up afresh; a book without one is looked up at every
    /// publication.
    @Test func theCoverIsLookedUpOncePerBook() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hb-covers-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try StorageDatabase(inMemoryWith: ManualDateSource(Date()))
        let library = BookLibrary(
            root: root, catalog: database.books, rules: StoredRuleSource(rules: database.replacementRules),
            audio: NoAudio(), dates: ManualDateSource(Date()))
        let recorder = RecordingNowPlaying()
        let nowPlaying = CoverFillingNowPlaying(inner: recorder, library: library)
        func cover(_ book: String, _ name: String) throws -> URL {
            let directory = root.appendingPathComponent(book, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(name)
            try Data([1]).write(to: url)
            return url
        }
        func info(_ book: String) -> NowPlayingInfo {
            NowPlayingInfo(
                bookID: book, bookTitle: "书", chapterTitle: "第一章", chapterIndex: 0, chapterCount: 1, elapsedSeconds: 0,
                rate: 1, state: .playing)
        }
        let jpeg = try cover("book-a", "cover.jpg")
        await nowPlaying.publish(info("book-a"))
        let early = try cover("book-a", "cover.a")
        await nowPlaying.publish(info("book-a"))
        #expect(recorder.infos.map(\.coverImageURL) == [jpeg, jpeg])

        try FileManager.default.removeItem(at: jpeg)
        await nowPlaying.publish(info("book-a"))
        #expect(recorder.infos.last?.coverImageURL == early)

        await nowPlaying.publish(info("book-b"))
        #expect(recorder.infos.last?.coverImageURL == nil)
        // Having none is not kept: a cover that comes while the book is published (a Replace
        // with a file that has one) shows at the next publication (decision 117).
        let late = try cover("book-b", "cover.png")
        await nowPlaying.publish(info("book-b"))
        #expect(recorder.infos.last?.coverImageURL == late)
        await nowPlaying.publish(info("book-a"))
        await nowPlaying.publish(info("book-b"))
        #expect(recorder.infos.last?.coverImageURL == late)
    }
}

/// A library whose books have no audio to remove.
private struct NoAudio: BookAudioRemoving {
    func removeAudio(ofBook bookID: String) async throws {}
}
