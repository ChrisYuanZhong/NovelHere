import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import SQLite3
import Storage
import Testing
import TTSPlanning
@testable import Listening
@testable import ListeningScheduler

/// What the facade keeps in step after launch (step 6) and the smaller entry points: rules,
/// resume positions, the retry tap, the lists the screens observe.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ObservationTests {
    /// PLAN 6.10: a rule saved by the rules screen changes the TTS text the library serves.
    @Test func aSavedRuleChangesTheTextThatIsSpoken() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        let before = try await rig.chapter(0, of: book.id)
        let index = try #require(before.sentences.firstIndex { $0.ttsText.contains("故乡") })
        try await rig.database.replacementRules.save(ReplacementRule(pattern: "故乡", replacement: "老家"))
        var after = before
        for _ in 0..<200 where after.sentences[index].ttsText == before.sentences[index].ttsText {
            await rig.settle()
            after = try await rig.chapter(0, of: book.id)
        }
        #expect(after.sentences[index].ttsText.contains("老家"))
        // Sentence indices stay: rules change TTS text only.
        #expect(after.sentences.map(\.sentence.range) == before.sentences.map(\.sentence.range))
    }

    /// A read of the rules fails (a row that cannot be read): Storage ends the observation.
    /// The facade takes it up again at the next return to the foreground, once the row
    /// reads, so the rule saved meanwhile still
    /// reaches the library, the rules screen's stream goes on, and the storage state says
    /// what happened in between.
    @Test func aRuleObservationThatAReadEndsIsTakenUpAgain() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        let before = try await rig.chapter(0, of: book.id)
        let index = try #require(before.sentences.firstIndex { $0.ttsText.contains("故乡") })
        var states = rig.services.storageState().makeAsyncIterator()
        #expect(await states.next(isolation: #isolation) == .readable)
        var rules = rig.services.replacementRules().makeAsyncIterator()
        #expect(await rules.next(isolation: #isolation) == [])

        try Self.execute(
            "INSERT INTO replacementRule (id, sortOrder, pattern, replacement, isRegex, scope, isEnabled) "
                + "VALUES ('not-a-uuid', 100, 'x', 'y', 0, 'ttsOnly', 1)",
            in: rig)
        let rule = ReplacementRule(pattern: "故乡", replacement: "老家")
        try await rig.database.replacementRules.save(rule)
        #expect(await states.next(isolation: #isolation) == .unreadable)
        try Self.execute("DELETE FROM replacementRule WHERE id = 'not-a-uuid'", in: rig)

        // The return to the foreground takes it up again.
        await rig.services.handle(.enteredForeground)
        await rig.run(for: 0.5)
        #expect(await states.next(isolation: #isolation) == .readable)
        #expect(await rules.next(isolation: #isolation) == [rule])
        let after = try await rig.chapter(0, of: book.id)
        #expect(after.sentences[index].ttsText.contains("老家"))
    }

    /// The same for the configs: the list the settings screen shows and the scheduler's
    /// configs follow the table again once it reads.
    @Test func aConfigObservationThatAReadEndsIsTakenUpAgain() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        var configs = rig.services.configs().makeAsyncIterator()
        #expect(await configs.next(isolation: #isolation)?.map(\.id) == [TestContent.configID])
        let id = TestContent.configID
        let json = try Self.value("SELECT json FROM ttsConfig WHERE id = '\(id)'", in: rig)

        try Self.execute("UPDATE ttsConfig SET json = '{' WHERE id = '\(id)'", in: rig)
        try await rig.database.cloudConfigs.markSucceeded(id: id)
        await rig.settle()
        // Mended, and the tier changed with it, so the list differs from the one shown.
        let quoted = json.replacingOccurrences(of: "'", with: "''")
        try Self.execute("UPDATE ttsConfig SET json = '\(quoted)', tier = 's0' WHERE id = '\(id)'", in: rig)
        rig.services.storage.retake()
        await rig.run(for: 0.5)

        #expect(await ConfigListTests.next(of: &configs) { $0.first?.tier == .s0 }?.map(\.id) == [id])
        let scheduled = await rig.services.scheduler.roster.all.first
        #expect(scheduled?.tier == .s0)
        #expect(scheduled?.hasSucceededBefore == true)
    }

    /// Runs one statement on the database file through a connection of its own, as a
    /// later version or a damaged file would leave it. GRDB's observations do not see such
    /// a write until the next write of their own.
    static func execute(_ sql: String, in rig: ServicesRig) throws {
        try withDatabase(of: rig) { database in
            guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    /// The first column of the first row `sql` returns, as text.
    static func value(_ sql: String, in rig: ServicesRig) throws -> String {
        try withDatabase(of: rig) { database in
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else {
                throw CocoaError(.fileReadUnknown)
            }
            return String(cString: text)
        }
    }

    private static func withDatabase<T>(of rig: ServicesRig, _ body: (OpaquePointer?) throws -> T) throws -> T {
        var database: OpaquePointer?
        let file = rig.directory.appendingPathComponent("NovelHere.sqlite")
        guard sqlite3_open(file.path, &database) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 2_000)
        return try body(database)
    }

    /// PLAN 6.3: the resume reserve of every recent book reaches the scheduler's retention.
    @Test func listeningPositionsBecomeResumePositions() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        try await rig.services.coordinator.seek(to: TextPosition(chapterIndex: 1, utf16Offset: 0))
        let stored = try #require(try await rig.storedPosition(bookID: book.id))
        for _ in 0..<200 where await rig.services.scheduler.resumePositions[book.id] != stored.position {
            await rig.settle()
        }
        #expect(await rig.services.scheduler.resumePositions[book.id] == stored.position)
    }

    /// PLAN 6.7 rule 2: the retry tap forces a check at once, also inside the failed-check
    /// schedule.
    @Test func theRetryTapChecksAtOnce() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        rig.cloud.setChecksPass(false)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 1)
        let checks = rig.cloud.checks.count
        #expect(checks >= 1)
        #expect(rig.cloud.requests.isEmpty)
        await rig.services.retryCloud()
        await rig.settle()
        #expect(rig.cloud.checks.count == checks + 1)
        #expect(rig.cloud.requests.isEmpty)
    }

    @Test func theScreensObserveBooksTheSnapshotAndTheVoices() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        var books = rig.services.books().makeAsyncIterator()
        #expect(await books.next(isolation: #isolation) == [])
        #expect(await rig.services.currentBooks() == [])
        let book = try await rig.importBook()
        #expect(await ConfigListTests.next(of: &books) { !$0.isEmpty }?.map(\.id) == [book.id])
        // Read once, without observing (app-ui-9).
        #expect(await rig.services.currentBooks()?.map(\.id) == [book.id])

        var snapshots = rig.services.nowPlaying().makeAsyncIterator()
        #expect(await snapshots.next(isolation: #isolation)?.state == .idle)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        #expect(await ConfigListTests.next(of: &snapshots) { $0.book != nil }?.book?.bookID == book.id)

        #expect(await rig.services.onDeviceVoices() == [LocalVoiceGroup(language: "zh-CN", voices: [ScriptedLocalVoices.voice])])
    }

    /// The scene's lifecycle reaches the download runner (design-3 §5.1–5.2): the background
    /// pauses a download that nothing keeps running, the foreground continues it, and the
    /// records the screens follow say so.
    @Test func theLifecycleReachesTheDownloads() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        rig.continued.answer(.unavailable)
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        await rig.services.handle(.enteredForeground)
        let id = try await rig.startDownload(book)
        var records = rig.services.downloads().makeAsyncIterator()
        #expect(await ConfigListTests.next(of: &records) { $0.first?.state == .active }?.first?.id == id)

        await rig.services.handle(.enteredBackground)
        await rig.settle()
        let paused = await ConfigListTests.next(of: &records) { $0.first?.state == .paused }
        #expect(paused?.first?.pauseReason == .stoppedInBackground)

        await rig.services.handle(.enteredForeground)
        await rig.settle()
        #expect(await ConfigListTests.next(of: &records) { $0.first?.state == .active }?.first?.id == id)
    }
}
