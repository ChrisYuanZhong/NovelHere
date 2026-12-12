CREATE TABLE activeListening (
    id INTEGER PRIMARY KEY NOT NULL CHECK (id = 1),
    bookID TEXT NOT NULL REFERENCES book(id) ON DELETE CASCADE
) STRICT;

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
, speechStart REAL) STRICT;

CREATE INDEX audioPiece_place ON audioPiece (bookID, chapterIndex, rangeStart, createdAt);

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
, styleVersion INTEGER NOT NULL DEFAULT 0) STRICT;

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

CREATE TABLE configHealth (
    configID TEXT PRIMARY KEY NOT NULL,
    consecutive429 INTEGER NOT NULL,
    first429At REAL,
    last429At REAL,
    quotaState TEXT NOT NULL CHECK (quotaState IN ('none', 'suspected', 'exhausted')),
    quotaEnteredAt REAL,
    savedAt REAL NOT NULL
) STRICT;

CREATE TABLE diagnostic (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    date REAL NOT NULL,
    kind TEXT NOT NULL,
    payload TEXT NOT NULL
) STRICT;

CREATE INDEX diagnostic_kind ON diagnostic (kind, id);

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

CREATE TABLE position (
    bookID TEXT NOT NULL REFERENCES book(id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK (kind IN ('reading', 'listening')),
    chapterIndex INTEGER NOT NULL,
    utf16Offset INTEGER NOT NULL,
    chapterTextHash TEXT NOT NULL,
    updatedAt REAL NOT NULL,
    PRIMARY KEY (bookID, kind)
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

CREATE TABLE settings (
    key TEXT PRIMARY KEY NOT NULL,
    value TEXT NOT NULL
) STRICT;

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
, firstRequestSize INTEGER, speed REAL) STRICT;

CREATE TABLE usage (
    keyFingerprint TEXT NOT NULL,
    period TEXT NOT NULL,
    committed INTEGER NOT NULL,
    lost INTEGER NOT NULL,
    pending INTEGER NOT NULL,
    PRIMARY KEY (keyFingerprint, period)
) STRICT;

CREATE TABLE usageLoss (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    keyFingerprint TEXT NOT NULL,
    date REAL NOT NULL,
    counted INTEGER NOT NULL
) STRICT;

CREATE INDEX usageLoss_key ON usageLoss (keyFingerprint, id);
