import Foundation
import ListeningContracts
import Synchronization
import Testing
import TTSControl
@testable import Storage

@Suite struct DiagnosticsLogTests {
    /// One event of every kind. The request, check and state payloads can only be built
    /// from a live gate; decoding gives the same values without one.
    static func oneOfEveryKind() throws -> [DiagnosticEvent] {
        func decoded<Payload: Decodable>(_ type: Payload.Type, _ json: String) throws -> Payload {
            try JSONDecoder().decode(type, from: Data(json.utf8))
        }
        let request = try decoded(
            RequestDiagnostic.self,
            """
            {"config":"#0a1b2c3d","host":"westus.tts.speech.microsoft.com","sessionGeneration":3,
             "purpose":"playback","characters":80,"reservedCounted":200,"receivedCounted":150,"lostCounted":50,
             "outcome":"startedThenDropped","status":200,"urlErrorCode":-1005,"canceledByUs":false,
             "unavailableReason":"cellularDenied","responseIsNotAudio":false,"endOfBodyUnverified":false,
             "wasResent":false,"reusedConnection":true,"networkProtocol":"h2","bytesReceived":4096,
             "retryAfterSeconds":30,"firstByteSeconds":0.25,"totalSeconds":1.5}
            """)
        let check = try decoded(
            CheckDiagnostic.self,
            """
            {"host":"westus.tts.speech.microsoft.com","sessionGeneration":3,"isForced":true,"result":"answered",
             "verdict":"passed","status":401,"roundTripSeconds":0.085}
            """)
        let state = try decoded(
            CloudStateDiagnostic.self,
            ##"{"config":"#0a1b2c3d","from":"healthy","to":"rateLimited","consecutiveRejections":2}"##)
        return [
            .request(request), .check(check), .cloudState(state),
            .networkPath(PathDiagnostic(NetworkPathReport(path: .none, isExpensive: true, unavailableReason: .wifiDenied))),
            .lifecycle(LifecycleDiagnostic(.sessionActivationFailed, code: 561_015_905, seconds: 12.5)),
            .playback(PlaybackDiagnostic(.stalled, value: 0.3)),
            .storage(StorageDiagnostic(.evicted, count: 2, bytes: 57_888)),
            .startup(StartupDiagnostic(
                trace: 9, kind: .start, stage: .permitGranted, milliseconds: 640, waitedFor: [.waitingForCheck])),
            .intent(IntentDiagnostic(.navigate, option: .bigStepBack, outcome: .done, milliseconds: 41)),
            .font(FontDiagnostic(.matchEnded, family: 3, trigger: .launchRemembered, network: .other, outcome: .onDevice, milliseconds: 121)),
        ]
    }

    /// A log without the line that opening a new database writes.
    private func makeLog(capacity: Int = DiagnosticsLog.defaultCapacity) async throws
        -> (database: StorageDatabase, log: DiagnosticsLog, dates: ManualDateSource) {
        let (database, dates) = try makeDatabase(diagnosticsCapacity: capacity)
        try await database.diagnostics.removeAll()
        return (database, database.diagnostics, dates)
    }

    @Test func aNewDatabaseLogsItsMigration() async throws {
        let (database, _) = try makeDatabase()
        let entries = try await database.diagnostics.page(limit: 10)
        // One line, counting every step of the schema.
        #expect(entries.map(\.event) == [.storage(StorageDiagnostic(.migrated, count: Schema.migrator.migrations.count))])
        #expect(Schema.migrator.migrations.count >= 2)
        #expect(entries.first?.date == Sample.now)
    }

    @Test func everyKindOfEventRoundTrips() async throws {
        let (_, log, _) = try await makeLog()
        let events = try Self.oneOfEveryKind()
        #expect(Set(events.map(\.kind)) == Set(DiagnosticEvent.Kind.allCases))
        for event in events {
            log.record(event)
        }
        let stored = try await log.page(limit: 100)
        #expect(stored.map(\.event) == events.reversed())
        #expect(try await log.count() == events.count)
    }

    @Test func eventsAreKeptInCallOrderWithTheTimeOfTheCall() async throws {
        let (_, log, dates) = try await makeLog()
        var expected: [(Date, DiagnosticEvent)] = []
        for index in 0..<50 {
            let event = DiagnosticEvent.playback(PlaybackDiagnostic(.seeked, value: Double(index)))
            expected.append((dates.now(), event))
            log.record(event)
            dates.advance(by: 0.25)
        }
        // The clock has moved on by the time anything is read: the stamps are of the calls.
        dates.advance(by: 1_000)
        let stored = try await log.page(limit: 100)
        #expect(stored.count == 50)
        #expect(stored.reversed().map(\.event) == expected.map(\.1))
        #expect(stored.reversed().map(\.date) == expected.map(\.0))
        #expect(stored.map(\.id) == stored.map(\.id).sorted(by: >))
    }

    @Test func recordDoesNotWaitForTheDatabase() async throws {
        let (database, log, _) = try await makeLog()
        // Another thread sits in a write transaction, so nothing can be written meanwhile.
        let write = HeldWrite(database)
        log.record(.lifecycle(LifecycleDiagnostic(.playRequested)))
        log.record(.lifecycle(LifecycleDiagnostic(.pauseRequested)))
        // Both calls are back while the transaction is still open.
        #expect(write.isHolding)

        write.release()
        #expect(try await log.page(limit: 10).map(\.event) == [
            .lifecycle(LifecycleDiagnostic(.pauseRequested)), .lifecycle(LifecycleDiagnostic(.playRequested)),
        ])
    }

    @Test func theLogIsARingOfItsCapacity() async throws {
        let (_, log, _) = try await makeLog(capacity: 5)
        // In several writes, so pruning has to work across them.
        for batch in 0..<4 {
            for index in 0..<3 {
                log.record(.playback(PlaybackDiagnostic(.seeked, value: Double(batch * 3 + index))))
            }
            log.flush()
            #expect(try await log.count() == min(5, (batch + 1) * 3))
        }
        let kept = try await log.page(limit: 100)
        #expect(kept.map(\.event) == [11, 10, 9, 8, 7].map { .playback(PlaybackDiagnostic(.seeked, value: $0)) })

        // One write larger than the capacity keeps its newest part.
        for index in 100..<120 {
            log.record(.playback(PlaybackDiagnostic(.seeked, value: Double(index))))
        }
        #expect(try await log.page(limit: 100).map(\.event)
            == [119, 118, 117, 116, 115].map { .playback(PlaybackDiagnostic(.seeked, value: $0)) })
    }

    @Test func pagesGoBackFromTheNewestAndCanBeOfOneKind() async throws {
        let (_, log, _) = try await makeLog()
        for index in 0..<6 {
            log.record(.playback(PlaybackDiagnostic(.seeked, value: Double(index))))
            log.record(.storage(StorageDiagnostic(.pieceStored, count: index)))
        }
        let first = try await log.page(limit: 4)
        #expect(first.count == 4)
        #expect(first[0].event == .storage(StorageDiagnostic(.pieceStored, count: 5)))
        let second = try await log.page(before: first.last?.id, limit: 4)
        #expect(second.first?.event == .storage(StorageDiagnostic(.pieceStored, count: 3)))
        #expect(Set(first.map(\.id)).isDisjoint(with: second.map(\.id)))

        let playback = try await log.page(limit: 4, kind: .playback)
        #expect(playback.map(\.event) == [5, 4, 3, 2].map { .playback(PlaybackDiagnostic(.seeked, value: $0)) })
        let older = try await log.page(before: playback.last?.id, limit: 4, kind: .playback)
        #expect(older.map(\.event) == [1, 0].map { .playback(PlaybackDiagnostic(.seeked, value: $0)) })
        #expect(try await log.page(limit: 0).isEmpty)
    }

    @Test func theExportIsOneLinePerEventOldestFirst() async throws {
        let (_, log, dates) = try await makeLog(capacity: 100)
        dates.set(Date(timeIntervalSince1970: 1_795_000_000.25))
        log.record(.storage(StorageDiagnostic(.evicted, count: 2, bytes: 57_888)))
        dates.advance(by: 61)
        log.record(.lifecycle(LifecycleDiagnostic(.sessionInterrupted, code: 1)))
        #expect(try await log.exportLines() == [
            #"2026-11-18T11:06:40.250Z storage {"bytes":57888,"count":2,"event":"evicted"}"#,
            #"2026-11-18T11:07:41.250Z lifecycle {"code":1,"event":"sessionInterrupted"}"#,
        ])
    }

    @Test func nothingKeyShapedReachesTheTableOrTheExport() async throws {
        let (database, log, _) = try await makeLog()
        // A payload can only carry text in a label, and a label made from a key is its hash.
        let check = try JSONDecoder().decode(
            CheckDiagnostic.self,
            from: Data(#"{"host":"\#(Sample.keyShapedText)","sessionGeneration":1,"isForced":false,"result":"noAnswer","verdict":"failed"}"#.utf8))
        log.record(.check(check))
        let lines = try await log.exportLines()
        #expect(lines.count == 1)
        #expect(!lines[0].contains(Sample.keyShapedText))
        #expect(try database.strings("SELECT payload FROM diagnostic").allSatisfy { !($0 ?? "").contains(Sample.keyShapedText) })
    }

    @Test func removingAllEmptiesTheLogAndIdsKeepGrowing() async throws {
        let (_, log, _) = try await makeLog()
        log.record(.playback(PlaybackDiagnostic(.endOfBook)))
        let before = try #require(try await log.page(limit: 1).first)
        try await log.removeAll()
        #expect(try await log.count() == 0)
        #expect(try await log.exportLines().isEmpty)

        log.record(.playback(PlaybackDiagnostic(.endOfBook)))
        let after = try #require(try await log.page(limit: 1).first)
        #expect(after.id > before.id)
    }

    @Test func aPayloadThisVersionCannotReadIsSkippedInPagesAndKeptInTheExport() async throws {
        let (database, log, _) = try await makeLog()
        log.record(.playback(PlaybackDiagnostic(.endOfBook)))
        log.flush()
        try database.execute(
            """
            INSERT INTO diagnostic (date, kind, payload) VALUES (0, 'playback', '{"event":"somethingNew"}');
            INSERT INTO diagnostic (date, kind, payload) VALUES (0, 'futureKind', '{}')
            """)
        #expect(try await log.page(limit: 10).map(\.event) == [.playback(PlaybackDiagnostic(.endOfBook))])
        #expect(try await log.exportLines().count == 3)
    }

    /// The stages of the lazy cut (gone with decision 50) that earlier builds recorded.
    @Test func aStartupStageThisVersionNoLongerHasIsSkippedInPages() async throws {
        let (database, log, _) = try await makeLog()
        let kept = StartupDiagnostic(trace: 1, kind: .retune, stage: .retuneCut, milliseconds: 900)
        log.record(.startup(StartupDiagnostic(trace: 1, kind: .retune, stage: .retuneAnchored, milliseconds: 2)))
        log.record(.startup(kept))
        log.flush()
        try database.execute(
            "UPDATE diagnostic SET payload = replace(payload, '\"retuneAnchored\"', '\"retuneReanchored\"')")
        #expect(try await log.page(limit: 10).map(\.event) == [.startup(kept)])
        #expect(try await log.exportLines().count == 2)
    }

    @Test func anEventThatCannotBeEncodedIsLeftOutAlone() async throws {
        let (_, log, _) = try await makeLog()
        log.record(.playback(PlaybackDiagnostic(.rateChanged, value: 1.5)))
        log.record(.playback(PlaybackDiagnostic(.stalled, value: .nan)))
        log.record(.playback(PlaybackDiagnostic(.recovered, value: 0.4)))
        #expect(try await log.page(limit: 10).map(\.event) == [
            .playback(PlaybackDiagnostic(.recovered, value: 0.4)), .playback(PlaybackDiagnostic(.rateChanged, value: 1.5)),
        ])
    }

    @Test func flushWritesWhatWasRecorded() throws {
        let (database, _) = try makeDatabase()
        database.diagnostics.record(.playback(PlaybackDiagnostic(.endOfBook)))
        database.diagnostics.flush()
        // Read behind the log's back: the rows are there, the migration line first.
        #expect(try database.strings("SELECT kind FROM diagnostic ORDER BY id") == ["storage", "playback"])
    }

    @Test func theCountIsObserved() async throws {
        let (_, log, _) = try await makeLog()
        let observed = Observed(log.observeCount())
        #expect(await observed.settles { $0 == 0 })
        log.record(.playback(PlaybackDiagnostic(.endOfBook)))
        log.record(.playback(PlaybackDiagnostic(.endOfBook)))
        #expect(await observed.settles { $0 == 2 })
        try await log.removeAll()
        #expect(await observed.settles { $0 == 0 })
    }
}
