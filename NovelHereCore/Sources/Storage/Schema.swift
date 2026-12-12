import Foundation
import GRDB
import TTSConfig

/// The schema, as a list of steps (PLAN 11).
///
/// A step that has shipped is never edited: a database in the field has run it, and the
/// migrator runs each step once. Every change to the schema is a new step appended to
/// `migrator`, with its own name.
///
/// Conventions of all steps: tables are STRICT; dates are REAL seconds since the reference
/// date (`Date.stored`); ids that are UUIDs are their upper-case text; a column holding a
/// structured value is JSON text; every row that belongs to a book references `book(id)`
/// with ON DELETE CASCADE, so deleting the book row removes them (`BookCatalog.deleteBook`).
/// No table is WITHOUT ROWID: SQLite does not report changes to such a table, and the
/// observation streams of this module would never hear of them.
enum Schema {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: v1)
        }
        migrator.registerMigration("v2") { db in
            try db.execute(sql: v2)
        }
        migrator.registerMigration("v3") { db in
            try db.execute(sql: v3)
        }
        migrator.registerMigration("v4") { db in
            try db.execute(sql: v4)
        }
        migrator.registerMigration("v5") { db in
            try db.execute(sql: v5)
        }
        migrator.registerMigration("v6") { db in
            try db.execute(sql: v6)
        }
        migrator.registerMigration("v7") { db in
            try db.execute(sql: v7)
        }
        migrator.registerMigration("v8") { db in
            try db.execute(sql: v8)
        }
        migrator.registerMigration("v9") { db in
            try countEachCharacterOnce(db)
        }
        return migrator
    }

    /// Decision 98: every character counts once, Chinese characters included. What earlier
    /// builds counted for an Azure key, each Chinese character twice (nearly all the text of
    /// the books NovelHere is made for), is halved: the usage of every period and the loss
    /// record of each key an Azure voice uses, and the counted characters and ratio of each
    /// download made only with Azure voices. A download keeps at least its characters
    /// covered, which a count of each character once never falls below. What an
    /// OpenAI-compatible server counted, always each character once, is left alone.
    static func countEachCharacterOnce(_ db: Database) throws {
        var azureKeys: Set<String> = []
        let configs = try Row.fetchAll(db, sql: "SELECT json, keyFingerprint FROM ttsConfig WHERE keyFingerprint IS NOT NULL")
        for row in configs {
            let text: String = row["json"]
            guard let json = try? JSONValue.parse(Data(text.utf8)), case .azure = StoredConfigReader.classify(json) else {
                continue
            }
            azureKeys.insert(UsageRepository.storedName(of: row["keyFingerprint"]))
        }
        for name in azureKeys.sorted() {
            try db.execute(
                sql: "UPDATE usage SET committed = committed / 2, lost = lost / 2, pending = pending / 2 WHERE keyFingerprint = ?",
                arguments: [name])
            try db.execute(sql: "UPDATE usageLoss SET counted = counted / 2 WHERE keyFingerprint = ?", arguments: [name])
        }
        try db.execute(
            sql: """
                UPDATE download SET
                    countedCharacters = min(countedCharacters, max(countedCharacters / 2, doneCharacters)),
                    countedRatio = min(countedRatio, max(countedRatio / 2, 1.0))
                WHERE NOT EXISTS (
                    SELECT 1 FROM downloadVoice WHERE downloadID = download.id AND voiceFamily != 'azure')
                """)
    }

    /// The one active listening progress (decision 91): the book whose listening the
    /// Continue actions, the reader's Play and Stop and a relaunch go back to, at most one,
    /// gone with its book. Every book keeps its own listening position; this names which one
    /// is listened to. Seeded with the book a relaunch reopened until now: the newest
    /// listening position.
    private static let v8 = """
        CREATE TABLE activeListening (
            id INTEGER PRIMARY KEY NOT NULL CHECK (id = 1),
            bookID TEXT NOT NULL REFERENCES book(id) ON DELETE CASCADE
        ) STRICT;
        INSERT INTO activeListening (id, bookID)
            SELECT 1, bookID FROM position WHERE kind = 'listening' ORDER BY updatedAt DESC, bookID LIMIT 1;
        """

    /// Decision 81: only a 400 or 415 for the same piece twice (about its text) writes an
    /// `.unusable` row now. Earlier builds also wrote one for an answer judged silent or far
    /// too short (a verdict decision 81 removed) and for other answers handed on; those
    /// rows cannot be told from a 400 or 415, so every one goes, once. A real 400 or 415 is
    /// learned again after two requests the service does not bill. The schema is unchanged.
    private static let v7 = """
        DELETE FROM audioPiece WHERE state = 'unusable';
        """

    /// The book's own formatting (decision 70): `book.styleVersion`, which importers the
    /// chapters' style runs come from (`BookRecord.styleVersion`). Every book stored before
    /// it reads 0, imported before the book's formatting was kept; the library recomputes
    /// those books' runs from their kept sources at launch, and their text stays.
    private static let v6 = """
        ALTER TABLE book ADD COLUMN styleVersion INTEGER NOT NULL DEFAULT 0;
        """

    /// A speed per voice and Play First as an order (requests-6 decisions 49, 51).
    ///
    /// `ttsConfig.speed` is each cloud voice's own speed (NULL reads as 1×), and
    /// `listening.onDeviceSpeed` the on-device voice's. Every config and the on-device voice
    /// start at the speed that was global (`listening.playbackRate`, the JSON text of a
    /// Double, which CAST reads); with no such row they stay at 1×, the old default. Play
    /// First = Downloads becomes the order Downloads, Current, Buffer; any other choice reads
    /// as the default order. The two old rows stay and are never written again.
    private static let v5 = """
        ALTER TABLE ttsConfig ADD COLUMN speed REAL;
        UPDATE ttsConfig SET speed = (SELECT CAST(value AS REAL) FROM settings WHERE key = 'listening.playbackRate');
        INSERT OR IGNORE INTO settings (key, value)
            SELECT 'listening.onDeviceSpeed', value FROM settings WHERE key = 'listening.playbackRate';
        INSERT OR IGNORE INTO settings (key, value)
            SELECT 'listening.playFirstOrder', '["downloads","current","buffer"]'
            FROM settings WHERE key = 'listening.playFirst' AND value = '"downloads"';
        """

    /// Downloads for offline listening (design-3 §4.1) and the configs' 429 evidence
    /// (design-3 §6.4).
    ///
    /// `offlineJob` goes: nothing ever wrote it. A `download` is text start..<end of one
    /// book at one speed, made by its starting voice and any voices it moved to
    /// (`downloadVoice`). Its audio is the `audioPiece` rows of the book whose fingerprint
    /// is one of its voices' and whose range overlaps start..<end: nothing per piece is
    /// stored here. Each voice's synthesis settings are frozen in `synthesis` (an
    /// `AzureVoiceConfig` as JSON, without a key), so an edit of the config cannot give a
    /// download's audio a fingerprint outside its rows.
    ///
    /// `configHealth` is the per-config part of the link memory (`LinkMemoryRepository`),
    /// all rows saved together at `savedAt`; the times are wall-clock dates.
    private static let v4 = """
        DROP TABLE offlineJob;

        CREATE TABLE download (
            id TEXT PRIMARY KEY NOT NULL,
            bookID TEXT NOT NULL REFERENCES book(id) ON DELETE CASCADE,
            sortOrder INTEGER NOT NULL,
            state TEXT NOT NULL CHECK (state IN ('active', 'paused', 'finished')),
            pauseReason TEXT CHECK (pauseReason IN
                ('user', 'appClosed', 'stoppedInBackground', 'storage', 'failed')),
            pauseDetail TEXT,
            requestedSeconds REAL,
            speed REAL NOT NULL,
            allowsCellular INTEGER NOT NULL,
            speaksChapterTitles INTEGER NOT NULL,
            skipsFrontMatter INTEGER NOT NULL,
            startChapter INTEGER NOT NULL, startOffset INTEGER NOT NULL, startTextHash TEXT,
            endChapter INTEGER NOT NULL, endOffset INTEGER NOT NULL,
            cursorChapter INTEGER NOT NULL, cursorOffset INTEGER NOT NULL,
            totalCharacters INTEGER NOT NULL,
            doneCharacters INTEGER NOT NULL,
            countedRatio REAL NOT NULL,
            countedCharacters INTEGER NOT NULL,
            topUps INTEGER NOT NULL DEFAULT 0,
            createdAt REAL NOT NULL, updatedAt REAL NOT NULL, finishedAt REAL
        ) STRICT;
        CREATE INDEX download_book ON download (bookID);

        CREATE TABLE downloadVoice (
            downloadID TEXT NOT NULL REFERENCES download(id) ON DELETE CASCADE,
            position INTEGER NOT NULL,
            configID TEXT NOT NULL,
            displayName TEXT NOT NULL,
            synthesis TEXT NOT NULL,
            voiceFamily TEXT NOT NULL, voiceName TEXT NOT NULL, voiceStyle TEXT,
            voicePitch TEXT, voiceFormat TEXT, voiceRate TEXT,
            fromChapter INTEGER NOT NULL, fromOffset INTEGER NOT NULL,
            reason TEXT NOT NULL CHECK (reason IN ('start', 'quota', 'rejected', 'busy', 'manual')),
            PRIMARY KEY (downloadID, position)
        ) STRICT;

        CREATE TABLE configHealth (
            configID TEXT PRIMARY KEY NOT NULL,
            consecutive429 INTEGER NOT NULL,
            first429At REAL,
            last429At REAL,
            quotaState TEXT NOT NULL CHECK (quotaState IN ('none', 'suspected', 'exhausted')),
            quotaEnteredAt REAL,
            savedAt REAL NOT NULL
        ) STRICT;
        """

    /// "First Request" (首次请求, design-2 §2.1): each config's first request size; NULL
    /// for the default (`FirstRequestSize.defaultCharacters`).
    private static let v3 = """
        ALTER TABLE ttsConfig ADD COLUMN firstRequestSize INTEGER;
        """

    /// `PieceTiming.speechStart` of every piece, next to `speechEnd`. Rows stored before it
    /// have none (NULL: unknown).
    private static let v2 = """
        ALTER TABLE audioPiece ADD COLUMN speechStart REAL;
        """

    /// The first schema: every table of PLAN 11, plus `usageLoss` (the loss record of
    /// PLAN 6.6) and `linkMemory` (PLAN 6.7 rule 4).
    private static let v1 = """
        CREATE TABLE book (
            id TEXT PRIMARY KEY NOT NULL,
            title TEXT NOT NULL,
            author TEXT,
            language TEXT,
            identifier TEXT,
            coverResource TEXT,
            format TEXT NOT NULL,
            sourceFileName TEXT NOT NULL,
            sourceEncoding TEXT,
            toc TEXT NOT NULL,
            chapterCount INTEGER NOT NULL,
            importedAt REAL NOT NULL
        ) STRICT;

        CREATE TABLE chapter (
            bookID TEXT NOT NULL REFERENCES book(id) ON DELETE CASCADE,
            chapterIndex INTEGER NOT NULL,
            title TEXT NOT NULL,
            textByteStart INTEGER NOT NULL,
            textByteEnd INTEGER NOT NULL,
            utf16Length INTEGER NOT NULL,
            textHash TEXT NOT NULL,
            isFrontMatter INTEGER NOT NULL,
            styleRuns TEXT NOT NULL,
            attachments TEXT NOT NULL,
            PRIMARY KEY (bookID, chapterIndex)
        ) STRICT;

        -- One reading and one listening position per book (PLAN 6.11), each with the hash
        -- of the chapter text it points into (PLAN 4.1).
        CREATE TABLE position (
            bookID TEXT NOT NULL REFERENCES book(id) ON DELETE CASCADE,
            kind TEXT NOT NULL CHECK (kind IN ('reading', 'listening')),
            chapterIndex INTEGER NOT NULL,
            utf16Offset INTEGER NOT NULL,
            chapterTextHash TEXT NOT NULL,
            updatedAt REAL NOT NULL,
            PRIMARY KEY (bookID, kind)
        ) STRICT;

        CREATE TABLE bookmark (
            id TEXT PRIMARY KEY NOT NULL,
            bookID TEXT NOT NULL REFERENCES book(id) ON DELETE CASCADE,
            chapterIndex INTEGER NOT NULL,
            utf16Offset INTEGER NOT NULL,
            chapterTextHash TEXT NOT NULL,
            note TEXT,
            createdAt REAL NOT NULL,
            UNIQUE (bookID, chapterIndex, utf16Offset)
        ) STRICT;

        -- `json` is the imported object with every secret replaced by a placeholder; the
        -- secrets are in the Keychain under the config's id. `keyFingerprint` is
        -- ConfigSecrets.keyFingerprint, never a key.
        CREATE TABLE ttsConfig (
            id TEXT PRIMARY KEY NOT NULL,
            sortOrder INTEGER NOT NULL,
            name TEXT NOT NULL,
            json TEXT NOT NULL,
            isEnabled INTEGER NOT NULL,
            tier TEXT NOT NULL CHECK (tier IN ('f0', 's0', 'unknown')),
            hasSucceededBefore INTEGER NOT NULL,
            requestSize INTEGER,
            requestsPerMinute INTEGER,
            monthlyAllowance INTEGER,
            usageResetDay INTEGER,
            keyFingerprint TEXT
        ) STRICT;

        CREATE TABLE replacementRule (
            id TEXT PRIMARY KEY NOT NULL,
            sortOrder INTEGER NOT NULL,
            pattern TEXT NOT NULL,
            replacement TEXT NOT NULL,
            isRegex INTEGER NOT NULL,
            scope TEXT NOT NULL CHECK (scope IN ('ttsOnly', 'displayAndTTS')),
            isEnabled INTEGER NOT NULL,
            bookID TEXT REFERENCES book(id) ON DELETE CASCADE
        ) STRICT;
        CREATE INDEX replacementRule_book ON replacementRule (bookID);

        -- `sentences` and `sentenceOffsets` come last and are read only with a whole
        -- record: the summary query names the columns before them.
        CREATE TABLE audioPiece (
            id TEXT PRIMARY KEY NOT NULL,
            bookID TEXT NOT NULL REFERENCES book(id) ON DELETE CASCADE,
            chapterIndex INTEGER NOT NULL,
            rangeStart INTEGER NOT NULL,
            rangeEnd INTEGER NOT NULL,
            voiceFamily TEXT NOT NULL,
            voiceName TEXT NOT NULL,
            voiceStyle TEXT,
            voicePitch TEXT,
            voiceFormat TEXT NOT NULL,
            voiceRate TEXT,
            duration REAL NOT NULL,
            byteCount INTEGER NOT NULL,
            isPinned INTEGER NOT NULL,
            createdAt REAL NOT NULL,
            lastPlayed REAL,
            fileName TEXT NOT NULL,
            state TEXT NOT NULL CHECK (state IN ('partial', 'complete', 'unusable')),
            speechEnd REAL,
            speechLevelDBFS REAL,
            sentences TEXT NOT NULL,
            sentenceOffsets TEXT
        ) STRICT;
        CREATE INDEX audioPiece_place ON audioPiece (bookID, chapterIndex, rangeStart, createdAt);

        -- Counted characters per key and accounting period (UsagePeriod.id). In both usage
        -- tables `keyFingerprint` is a digest of the fingerprint the ledger is keyed by
        -- (UsageRepository.storedName), not the fingerprint itself.
        CREATE TABLE usage (
            keyFingerprint TEXT NOT NULL,
            period TEXT NOT NULL,
            committed INTEGER NOT NULL,
            lost INTEGER NOT NULL,
            pending INTEGER NOT NULL,
            PRIMARY KEY (keyFingerprint, period)
        ) STRICT;

        -- The recent losses of a key, one row per lost request, oldest first by id.
        CREATE TABLE usageLoss (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            keyFingerprint TEXT NOT NULL,
            date REAL NOT NULL,
            counted INTEGER NOT NULL
        ) STRICT;
        CREATE INDEX usageLoss_key ON usageLoss (keyFingerprint, id);

        -- CloudGate's memory of each host, all rows saved together at `savedAt`.
        CREATE TABLE linkMemory (
            host TEXT PRIMARY KEY NOT NULL,
            sortOrder INTEGER NOT NULL,
            lossLevel INTEGER NOT NULL,
            gateOpensInSeconds REAL,
            ceiling INTEGER,
            ceilingSecondsLeft REAL NOT NULL,
            ceilingHeldSecondsLeft REAL NOT NULL,
            savedAt REAL NOT NULL
        ) STRICT;

        -- A buffering job (PLAN 9): chapters firstChapter..<endChapter of one book. What
        -- is already bought is in audioPiece; the job holds the range and its progress.
        CREATE TABLE offlineJob (
            id TEXT PRIMARY KEY NOT NULL,
            bookID TEXT NOT NULL REFERENCES book(id) ON DELETE CASCADE,
            firstChapter INTEGER NOT NULL,
            endChapter INTEGER NOT NULL,
            state TEXT NOT NULL CHECK (state IN ('waiting', 'running', 'paused', 'finished')),
            totalCharacters INTEGER NOT NULL,
            completedCharacters INTEGER NOT NULL,
            createdAt REAL NOT NULL,
            updatedAt REAL NOT NULL
        ) STRICT;
        CREATE INDEX offlineJob_book ON offlineJob (bookID);

        CREATE TABLE settings (
            key TEXT PRIMARY KEY NOT NULL,
            value TEXT NOT NULL
        ) STRICT;

        -- The diagnostics log: a ring, oldest rows deleted. `payload` is the JSON of the
        -- event's payload; it has no free text (see DiagnosticEvent).
        CREATE TABLE diagnostic (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            date REAL NOT NULL,
            kind TEXT NOT NULL,
            payload TEXT NOT NULL
        ) STRICT;
        CREATE INDEX diagnostic_kind ON diagnostic (kind, id);
        """
}
