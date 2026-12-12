import Foundation
import GRDB
import Testing
import TTSConfig
@testable import Storage

/// Step v9 (decision 98): what earlier builds counted for an Azure key, each Chinese
/// character twice, is halved once; an OpenAI-compatible server's count is left alone.
@Suite struct CountEachCharacterOnceTests {
    static let azureKey = "0123456789abcdef"
    static let serverKey = "fedcba9876543210"
    /// A key no config uses any more.
    static let goneKey = "aaaaaaaaaaaaaaaa"

    @Test func theStepHalvesWhatAzureKeysCounted() throws {
        let directory = try TemporaryDirectory()
        let azure = String(decoding: CloudConfigTests.configFile(key: "{{NOVELHERE_SECRET}}").serialized(), as: UTF8.self)
        let server = String(
            decoding: OpenAICompatibleVoiceConfig(baseURL: "http://tts.example:8000/v1", model: "m", voice: "v")
                .makeStoredJSON(name: "Server", id: "server").serialized(),
            as: UTF8.self)
        let names = [Self.azureKey, Self.serverKey, Self.goneKey].map(UsageRepository.storedName(of:))
        try FileManager.default.createDirectory(
            at: directory.databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            let queue = try DatabaseQueue(path: directory.databaseURL.path)
            try Schema.migrator.migrate(queue, upTo: "v8")
            try queue.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO ttsConfig (id, sortOrder, name, json, isEnabled, tier, hasSucceededBefore, keyFingerprint)
                        VALUES ('azure', 0, 'Azure', ?, 1, 'f0', 1, ?), ('server', 1, 'Server', ?, 1, 'unknown', 1, ?);
                        INSERT INTO usage (keyFingerprint, period, committed, lost, pending) VALUES
                            (?, '2026-11-01', 400001, 3001, 0), (?, '2026-12-01', 785509, 2000, 14),
                            (?, '2026-12-01', 9000, 100, 0), (?, '2026-12-01', 5000, 0, 0);
                        INSERT INTO usageLoss (keyFingerprint, date, counted) VALUES (?, 0, 1401), (?, 0, 700);
                        INSERT INTO book (id, title, format, sourceFileName, toc, chapterCount, importedAt)
                            VALUES ('book', 'T', 'txt', 'a.txt', '[]', 1, 0);
                        """,
                    arguments: [
                        azure, Self.azureKey, server, Self.serverKey,
                        names[0], names[0], names[1], names[2], names[0], names[1],
                    ])
                // Chinese on Azure; English on Azure (its count was about its characters
                // already); one that moved to the server.
                for (id, done, counted, ratio) in [("zh", 10_000, 19_700, 1.97), ("en", 1_000, 1_020, 1.02), ("mixed", 1_000, 1_500, 1.97)] {
                    try db.execute(
                        sql: """
                            INSERT INTO download (id, bookID, sortOrder, state, speed, allowsCellular, speaksChapterTitles,
                                skipsFrontMatter, startChapter, startOffset, endChapter, endOffset, cursorChapter, cursorOffset,
                                totalCharacters, doneCharacters, countedRatio, countedCharacters, createdAt, updatedAt)
                            VALUES (?, 'book', 0, 'paused', 1, 0, 1, 1, 0, 0, 1, 0, 0, 0, 20000, ?, ?, ?, 0, 0)
                            """,
                        arguments: [id, done, ratio, counted])
                    try db.execute(
                        sql: """
                            INSERT INTO downloadVoice (downloadID, position, configID, displayName, synthesis, voiceFamily,
                                voiceName, fromChapter, fromOffset, reason)
                            VALUES (?, 0, 'azure', 'Azure', '{}', 'azure', 'zh-CN-XiaoxiaoNeural', 0, 0, 'start')
                            """,
                        arguments: [id])
                }
                try db.execute(
                    sql: """
                        INSERT INTO downloadVoice (downloadID, position, configID, displayName, synthesis, voiceFamily,
                            voiceName, fromChapter, fromOffset, reason)
                        VALUES ('mixed', 1, 'server', 'Server', '{}', 'openai-compatible', 'v', 0, 500, 'quota')
                        """)
            }
        }

        let database = try directory.open()
        let usage = try database.strings(
            "SELECT keyFingerprint || ' ' || period || ' ' || committed || '/' || lost || '/' || pending FROM usage ORDER BY rowid")
        #expect(usage == [
            "\(names[0]) 2026-11-01 200000/1500/0", "\(names[0]) 2026-12-01 392754/1000/7",
            "\(names[1]) 2026-12-01 9000/100/0", "\(names[2]) 2026-12-01 5000/0/0",
        ])
        #expect(try database.strings("SELECT counted FROM usageLoss ORDER BY id") == ["700", "700"])
        let downloads = try database.strings("SELECT id || ' ' || countedCharacters || ' ' || countedRatio FROM download ORDER BY id")
        #expect(downloads == ["en 1000 1.0", "mixed 1500 1.97", "zh 10000 1.0"])
    }
}
