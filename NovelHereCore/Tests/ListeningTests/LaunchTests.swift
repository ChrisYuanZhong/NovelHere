import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import SQLite3
import Storage
import Testing
import TTSConfig
import TTSPlanning
@testable import Listening
@testable import ListeningScheduler

/// Launch (PLAN 7, 8, 11): what is built from what, what a failure leaves alone, and that
/// opening the app never starts audio.
@MainActor @Suite(.serialized) struct LaunchTests {
    /// A database written by a later version of the app is refused, and the audio files
    /// stay: reconciling them against an empty index would delete them all.
    @Test func aNewerSchemaFailsTheLaunchAndLeavesTheAudioAlone() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(until: { rig.audioFiles().complete.count >= 2 }, limit: 20)
        await rig.services.coordinator.pause()
        await rig.settle()
        let files = rig.audioFiles().complete
        #expect(files.count >= 2)

        try Self.markNewerSchema(rig.directory.appendingPathComponent("NovelHere.sqlite"))
        let next = rig.relaunched()
        await #expect(throws: LaunchError.database(.newerSchema)) { try await next.launch() }
        #expect(next.audioFiles().complete == files)
        #expect(FileManager.default.fileExists(atPath: rig.directory.appendingPathComponent("Books/\(book.id)").path))
        #expect(next.cloud.requests.isEmpty)
    }

    @Test func aBooksDirectoryThatCannotBeMadeIsAFileSystemError() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try FileManager.default.createDirectory(at: rig.directory, withIntermediateDirectories: true)
        try Data("in the way".utf8).write(to: rig.directory.appendingPathComponent("Books"))
        await #expect {
            try await rig.launch()
        } throws: { error in
            if case LaunchError.fileSystem = error { true } else { false }
        }
    }

    @Test func anAudioDirectoryThatCannotBeMadeIsAnAudioStoreError() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try FileManager.default.createDirectory(at: rig.directory, withIntermediateDirectories: true)
        try Data("in the way".utf8).write(to: rig.directory.appendingPathComponent("Audio"))
        await #expect {
            try await rig.launch()
        } throws: { error in
            if case LaunchError.audioStore = error { true } else { false }
        }
    }

    /// The most recent book opens paused at its position: no session, no renderer, no
    /// request (PLAN 7 "Opening the app: shows paused; never autoplays"). A directory under
    /// Books/ that no book stands for is gone.
    @Test func theLastBookOpensPausedAndOrphansAreRemoved() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let older = try await rig.importBook(TestContent.paragraphs[3])
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: older.id, at: .bookStart)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        await rig.settle()
        rig.dates.advance(by: 1)
        // A seek writes the listening position where it lands (the listener chose it).
        try await rig.services.coordinator.seek(to: TextPosition(chapterIndex: 2, utf16Offset: 0))
        await rig.settle()
        _ = try await rig.storedPosition(bookID: book.id)
        let orphan = rig.directory.appendingPathComponent("Books/not-a-book")
        try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        #expect(next.snapshot.book?.bookID == book.id)
        #expect(next.snapshot.chapterIndex == 2)
        #expect(next.snapshot.state == .paused)
        #expect(next.session.activations == 0)
        #expect(next.cloud.requests.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        // Now Playing shows the book paused, so a remote command can reach the app.
        #expect(next.nowPlaying.infos.last?.state == .paused)
    }

    /// Decision 91: the launch reopens the active listening progress's book, though another
    /// book's listening position was saved after it (a book only opened to read keeps its
    /// own), and that book's listening is still the active one after the launch.
    @Test func theActiveListeningProgressReopensNotTheNewestListeningPosition() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let other = try await rig.importBook(TestContent.paragraphs[3])
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .chapter(1))
        await rig.settle()
        _ = try #require(try await rig.storedPosition(bookID: book.id))
        rig.dates.advance(by: 1)
        try await rig.database.positions.save(
            TextPosition(chapterIndex: 0, utf16Offset: 0), kind: .listening, bookID: other.id, chapterTextHash: "h")
        #expect(try await rig.database.positions.activeListeningBookID() == book.id)

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        #expect(next.snapshot.book?.bookID == book.id)
        #expect(next.snapshot.chapterIndex == 1)
        #expect(next.snapshot.activeBookID == book.id)
        #expect(next.snapshot.state == .paused)
        #expect(next.nowPlaying.infos.last?.state == .paused)
    }

    /// Decision 91: after the app's Stop there is no active listening progress, and the
    /// launch reopens no book, though another book keeps its listening position (before,
    /// the newest of those reopened and Continue played it).
    @Test func afterTheAppsStopTheLaunchReopensNoBook() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let older = try await rig.importBook(TestContent.paragraphs[3])
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: older.id, at: .bookStart)
        await rig.settle()
        rig.dates.advance(by: 1)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        await rig.settle()
        await rig.services.stopListening(bookID: book.id, readerPlace: nil, from: .reader)
        await rig.settle()
        #expect(try await rig.storedPosition(bookID: book.id) == nil)
        #expect(try await rig.storedPosition(bookID: older.id) != nil)
        #expect(try await rig.database.positions.activeListeningBookID() == nil)

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        #expect(next.snapshot.book == nil)
        #expect(next.snapshot.activeBookID == nil)
        #expect(next.nowPlaying.infos.isEmpty)
        #expect(try await next.storedPosition(bookID: older.id) != nil)
    }

    /// PLAN 6.3: retention runs once at launch, before anything is planned. Over the size
    /// cap, audio behind a resume position goes first.
    @Test func retentionRunsAtLaunch() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 40)
        await rig.services.coordinator.pause()
        await rig.settle()
        let position = try #require(try await rig.storedPosition(bookID: book.id))
        try await rig.services.update(ListeningSettings.buffer, to: BufferSettings(sizeCapBytes: 1))
        await rig.settle()
        let behind = try rig.pieceRows(bookID: book.id).filter {
            $0.chapterIndex < position.position.chapterIndex
                || ($0.chapterIndex == position.position.chapterIndex && $0.utf16Range.upperBound <= position.position.utf16Offset)
        }
        #expect(!behind.isEmpty)

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        let kept = Set(try next.pieceRows(bookID: book.id).map(\.id))
        #expect(kept.isDisjoint(with: behind.map(\.id)))
        #expect(!kept.isEmpty)
        #expect(try next.storeProblems() == [])
    }

    /// design-2 §1.8: the launch's retention knows what playback would ask for now. Audio
    /// made at 1× is not current once the speed is 1.5×: over the size cap it keeps no
    /// resume reserve and goes, where at 1× the reserve stays (`retentionRunsAtLaunch`).
    @Test func audioOfAnotherSpeedKeepsNoReserveAtLaunch() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 40)
        await rig.services.coordinator.pause()
        await rig.settle()
        #expect(try rig.pieceRows(bookID: book.id).allSatisfy { $0.fingerprint.serverRate == nil })
        try await rig.services.update(ListeningSettings.buffer, to: BufferSettings(sizeCapBytes: 1))
        // The voice's own speed (requests-6 decision 49), in its config row.
        try await rig.services.saveAzureVoice(id: TestContent.configID, AzureVoiceChanges(speed: 1.5))
        await rig.settle()
        #expect(!(try rig.pieceRows(bookID: book.id)).isEmpty)

        let stored = try await rig.database.cloudConfigs.all()
        let current = NovelHereServices.currentFingerprints(stored)
        #expect(current.map(\.serverRate) == ["1.50"])
        var atOne = stored
        atOne[0].speed = nil
        #expect(NovelHereServices.currentFingerprints(atOne).map(\.serverRate) == [nil])

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        #expect(try next.pieceRows(bookID: book.id).isEmpty)
        #expect(try next.storeProblems() == [])
    }

    /// An edited config file with a new key was committed and the process died between the
    /// two writes of the commit: the new key is in the secret store, the row still names
    /// the old key's fingerprint (review probe). The next launch names the stored key, in
    /// the row and in what the scheduler gets, so the ledger, limiter, loss record and
    /// health of the key requests are made with steer them.
    @Test func aRowNamesTheKeyTheStoreHoldsAfterAKillBetweenTheTwo() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let reference = SecretReference(configID: TestContent.configID)
        let before = try #require(rig.secrets.secrets(for: reference)?.keyFingerprint)
        // The commit stored the new secrets and was killed before it wrote the row.
        rig.secrets.store(ConfigSecrets(primary: "another-placeholder-key-for-novelhere-tests"), for: reference)
        let now = try #require(rig.secrets.secrets(for: reference)?.keyFingerprint)
        #expect(now != before)

        let next = rig.relaunched()
        try await next.launch()
        let row = try #require(try await next.database.cloudConfigs.config(id: TestContent.configID))
        #expect(row.keyFingerprint == now)
        #expect(await next.services.scheduler.roster.all.first?.keyFingerprint == now)
    }

    /// The store no longer holds a config's key (a device restored from a backup, which
    /// carries the rows and not the Keychain): the row is marked as having none, and the
    /// list says so, instead of a config the scheduler takes for usable.
    @Test func aRowWhoseKeyIsGoneHasNoneAtTheNextLaunch() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        rig.secrets.remove(SecretReference(configID: TestContent.configID))

        let next = rig.relaunched()
        try await next.launch()
        let row = try #require(try await next.database.cloudConfigs.config(id: TestContent.configID))
        #expect(row.keyFingerprint == nil)
        #expect(await next.services.scheduler.roster.usable.isEmpty)
        var configs = next.services.configs().makeAsyncIterator()
        #expect(await configs.next(isolation: #isolation)?.map(\.hasKey) == [false])
    }

    /// A secret store that cannot be read at launch (before the first unlock) says nothing
    /// about the keys: every row stays as it is.
    @Test func anUnreadableSecretStoreLeavesTheRowsAlone() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let row = try #require(try await rig.database.cloudConfigs.config(id: TestContent.configID))

        let next = rig.relaunched()
        var environment = next.environment
        environment.secrets = UnavailableSecretStore()
        let services = try await NovelHereServices.launch(environment)
        #expect(try await services.database.cloudConfigs.config(id: TestContent.configID) == row)
        #expect(await services.scheduler.roster.all.first?.keyFingerprint == row.keyFingerprint)
    }

    /// What a later version's migration would leave: an applied step this one does not know.
    /// design-3 §5.5: "active" means running in this process, so a launch writes every
    /// active download as paused(appClosed) before the scheduler hears of any, and gives the
    /// scheduler every download's hold before it starts (retention respects them).
    @Test func activeDownloadsArePausedAsAppClosedAndTheirHoldsReachTheScheduler() async throws {
        let rig = ServicesRig()
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        let config = try #require(try await rig.database.cloudConfigs.all().first)
        let azure = try #require(StoredConfigShape(config).azure)
        let start = TextPosition(chapterIndex: 0, utf16Offset: 0)
        let row = StoredDownload(
            bookID: book.id, requestedSeconds: nil, speed: 1, allowsCellular: false, speaksChapterTitles: true,
            skipsFrontMatter: true, start: start, startTextHash: nil, end: TextPosition(chapterIndex: 1, utf16Offset: 0),
            totalCharacters: 400, countedRatio: 2)
        // Written as a killed process left it: active, never paused.
        let stored = try await rig.database.downloads.create(
            download: row,
            startingVoice: StoredDownloadVoice(configID: config.id, displayName: config.name, synthesis: azure, from: start, reason: .start))

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch(consenting: false)
        let relaunched = try #require(try await next.database.downloads.download(id: stored.id))
        #expect(relaunched.state == .paused)
        #expect(relaunched.pauseReason == .appClosed)
        #expect(await next.services.scheduler.allDownloadHolds == [relaunched.hold])
        #expect(await next.services.downloadRunner.current.running == nil)
        #expect(next.cloud.requests.isEmpty)
    }

    static func markNewerSchema(_ file: URL) throws {
        var database: OpaquePointer?
        guard sqlite3_open(file.path, &database) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 2_000)
        guard sqlite3_exec(database, "INSERT INTO grdb_migrations (identifier) VALUES ('v999')", nil, nil, nil) == SQLITE_OK
        else { throw CocoaError(.fileWriteUnknown) }
    }
}

/// The Keychain before the first unlock: every call fails.
struct UnavailableSecretStore: SecretStore {
    static let interactionNotAllowed: Int32 = -25308

    func secrets(for reference: SecretReference) throws(SecretStoreError) -> ConfigSecrets? {
        throw .unavailable(code: Self.interactionNotAllowed)
    }

    func store(_ secrets: ConfigSecrets, for reference: SecretReference) throws(SecretStoreError) {
        throw .unavailable(code: Self.interactionNotAllowed)
    }

    func remove(_ reference: SecretReference) throws(SecretStoreError) {
        throw .unavailable(code: Self.interactionNotAllowed)
    }

    func references() throws(SecretStoreError) -> [SecretReference] {
        throw .unavailable(code: Self.interactionNotAllowed)
    }
}
