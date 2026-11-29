import GRDB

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
        return migrator
    }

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
