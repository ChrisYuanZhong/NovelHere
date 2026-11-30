import CoreModel
import Foundation
import ListeningContracts
import TTSPlanning

// What the listening layer reads of a book: its outline, and one chapter at a time with its
// sentences and their TTS text. `BookLibrary` implements `BookTextSource`; the scheduler and
// the coordinator read through it, so all three agree on sentence indices: an index is a
// position in `PreparedChapter.sentences`, which only the display text decides (the
// splitter runs on the frozen display text, rules change TTS text only).

/// Why a book's text could not be served.
public enum BookTextError: Error, Equatable, Sendable {
    /// No book with this id (never imported, or deleted).
    case unknownBook
    case chapterOutOfRange(Int)
    /// The book's text file is missing or does not hold the bytes its chapter row
    /// describes (`ChapterRecord.content(inTextFile:)` returned nil): the text cannot be
    /// trusted, nothing is played or bought from it.
    case textUnavailable
    /// The catalog could not be read.
    case storage
    /// The book has no resource of that name (`BookLibrary.resource(bookID:named:)`); a TXT
    /// book has none at all.
    case resourceNotFound
}

/// What changed in the text a `BookTextSource` serves. Readers that keep prepared chapters
/// drop the ones named and fetch them again.
public enum BookTextChange: Sendable, Equatable {
    /// Replacement rules changed: the TTS text of the named book's chapters (nil: of every
    /// book) may differ. Sentence indices do not change.
    case rulesChanged(bookID: String?)
    /// The book was re-imported (`BookCatalog.replaceContents`): chapters, their text and
    /// their sentences may all differ.
    case bookReplaced(bookID: String)
    case bookRemoved(bookID: String)
}

/// One chapter of a book as the outline lists it.
public struct ChapterOutline: Sendable, Equatable {
    public var index: Int
    public var title: String
    public var utf16Length: Int
    /// `ChapterRecord.textHash`: stored with every listening position (PLAN 4.1).
    public var textHash: String
    /// Cover, production notes, copyright pages (PLAN 4.3, 6.11).
    public var isFrontMatter: Bool

    public init(index: Int, title: String, utf16Length: Int, textHash: String, isFrontMatter: Bool) {
        self.index = index
        self.title = title
        self.utf16Length = utf16Length
        self.textHash = textHash
        self.isFrontMatter = isFrontMatter
    }

    public init(_ record: ChapterRecord) {
        self.init(
            index: record.index, title: record.title, utf16Length: record.utf16Length, textHash: record.textHash,
            isFrontMatter: record.isFrontMatter)
    }
}

/// A book without its text: what the coordinator needs to move between chapters and to
/// show the book, and what the scheduler needs to plan into the next chapter.
public struct BookOutline: Sendable, Equatable {
    public var bookID: String
    public var metadata: BookMetadata
    public var format: BookFormat
    public var toc: [TOCEntry]
    /// In index order, 0..<chapterCount.
    public var chapters: [ChapterOutline]

    public init(bookID: String, metadata: BookMetadata, format: BookFormat, toc: [TOCEntry], chapters: [ChapterOutline]) {
        self.bookID = bookID
        self.metadata = metadata
        self.format = format
        self.toc = toc
        self.chapters = chapters
    }

    public init(_ book: BookRecord, chapters: [ChapterRecord]) {
        self.init(
            bookID: book.id, metadata: book.metadata, format: book.format, toc: book.toc,
            chapters: chapters.sorted { $0.index < $1.index }.map(ChapterOutline.init))
    }

    /// The chapter continuous playback goes on with after `index`: the next one, passing
    /// over front matter when `skippingFrontMatter` (PLAN 6.11). Nil at the end of the book.
    ///
    /// The scheduler plans into the same chapter the coordinator will play next, so both
    /// call this and nothing else.
    public func chapterToListen(after index: Int, skippingFrontMatter: Bool) -> Int? {
        chapters.first { $0.index > index && !(skippingFrontMatter && $0.isFrontMatter) }?.index
    }

    /// Where listening from the start of the book begins: the first chapter, or the first
    /// that is not front matter when `skippingFrontMatter`. Nil for a book whose every
    /// chapter is skipped (or that has none).
    public func firstChapterToListen(skippingFrontMatter: Bool) -> Int? {
        chapterToListen(after: -1, skippingFrontMatter: skippingFrontMatter)
    }
}

/// One chapter ready for listening: its display text, its sentences (`SentenceSplitter`)
/// and their TTS text (`TTSTextPipeline`: the frozen built-in rules, then the user's
/// replacement rules for this book).
///
/// Made by `BookLibrary` (cached there with bounded memory) and by tests. A value: a reader
/// may keep it as long as no `BookTextChange` names its book.
public struct PreparedChapter: Sendable {
    public let bookID: String
    public let index: Int
    public let title: String
    /// The normalized display text: what positions, highlight ranges and sentence ranges
    /// point into.
    public let text: String
    /// `ChapterRecord.textHash`.
    public let textHash: String
    public let isFrontMatter: Bool
    /// Every sentence of the chapter in text order, skipped ones (empty TTS text) included.
    /// A sentence index anywhere in the listening layer is an index into this.
    public let sentences: [TTSSentence]
    /// The sentences of the chapter heading: those at the start of the chapter that lie
    /// inside a heading style run (TXT: the heading line; EPUB: a leading `<h1>`...`<h6>`).
    /// Empty when the chapter does not start with a heading. Spoken only while "chapter
    /// titles are spoken" is on (PLAN 6.11), see `sentences(speakingTitle:)`.
    public let titleSentences: Range<Int>

    /// The pipeline a book's chapters are prepared with: the frozen built-in rules, then
    /// the enabled rules that are global or belong to `bookID`, in the user's order. Rules of
    /// the "显示 + 朗读" scope are applied to the TTS text like "仅朗读" rules: the display
    /// text is frozen at import, so they cannot change what positions point into (PLAN 6.10
    /// "rules never shift bookmarks"); showing the replacement is the reader's business.
    public static func pipeline(rules: [ReplacementRule], bookID: String) -> TTSTextPipeline {
        let spoken = rules.map { rule in
            var rule = rule
            if rule.scope == .displayAndTTS { rule.scope = .ttsOnly }
            return rule
        }
        return TTSTextPipeline(rules: spoken, bookID: bookID)
    }

    /// Splits `content.text` and runs the pipeline over every sentence
    /// (`preparedSentences`).
    public init(
        bookID: String, index: Int, content: ChapterContent, textHash: String, pipeline: TTSTextPipeline,
        splitter: SentenceSplitter = SentenceSplitter()
    ) {
        let sentences = Self.preparedSentences(of: content, pipeline: pipeline, splitter: splitter)
        self.bookID = bookID
        self.index = index
        title = content.title
        text = content.text
        self.textHash = textHash
        isFrontMatter = content.isFrontMatter
        self.sentences = sentences
        titleSentences = Self.leadingHeading(sentences, styleRuns: content.styleRuns)
    }

    /// What `sentences` is for a chapter of `content` prepared with `pipeline`. The facade
    /// calls it to compare the sentences under the rules in effect with those under a
    /// change of them, before the change is saved (PLAN 6.2).
    public static func preparedSentences(
        of content: ChapterContent, pipeline: TTSTextPipeline, splitter: SentenceSplitter = SentenceSplitter()
    ) -> [TTSSentence] {
        pipeline.prepare(splitter.sentences(in: content.text), in: content.text)
    }

    /// The sentences as playback and planning use them: with `speakingTitle` false the
    /// title sentences are skipped (empty TTS text), so they are neither bought nor played.
    /// The scheduler and the coordinator both read the setting from `ListeningDemand` and
    /// call this, so they skip the same sentences.
    public func sentences(speakingTitle: Bool) -> [TTSSentence] {
        guard !speakingTitle, !titleSentences.isEmpty else { return sentences }
        var result = sentences
        for index in titleSentences {
            result[index] = TTSSentence(sentence: sentences[index].sentence, ttsText: "")
        }
        return result
    }

    /// The sentence a position in the display text belongs to: the one whose range holds
    /// `utf16Offset`; for an offset between sentences (a "\n") or past the last one, the
    /// next sentence or else the last. Nil for a chapter without sentences.
    public func sentenceIndex(containing utf16Offset: Int) -> Int? {
        guard !sentences.isEmpty else { return nil }
        var low = 0
        var high = sentences.count
        // The first sentence that ends after the offset.
        while low < high {
            let middle = (low + high) / 2
            if sentences[middle].sentence.range.upperBound <= utf16Offset {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return min(low, sentences.count - 1)
    }

    private static func leadingHeading(_ sentences: [TTSSentence], styleRuns: [ChapterContent.StyleRun]) -> Range<Int> {
        let headings = styleRuns.compactMap { run -> Range<Int>? in
            if case .heading = run.kind { return run.range }
            return nil
        }
        let count = sentences.prefix { sentence in
            let range = sentence.sentence.range
            return headings.contains { $0.lowerBound <= range.lowerBound && range.upperBound <= $0.upperBound }
        }.count
        return 0..<count
    }
}

/// Where the listening layer reads books.
///
/// Implemented by `BookLibrary` and by in-memory fakes in tests. Called by the scheduler
/// (sentences to plan, chapters ahead) and the coordinator (sentences to play and
/// highlight, chapter titles, front matter).
///
/// Invariants:
/// - `chapter` returns the same sentences (ranges and paragraph indices) for a chapter
///   until a `BookTextChange.bookReplaced` or `.bookRemoved` names its book; only TTS text
///   may change, after `.rulesChanged`.
/// - Calls may be made from any task at any time, also while an import runs; they do not
///   wait for an import.
/// - `changes()` returns a new stream on every call, which gets every change made after the
///   call returned.
public protocol BookTextSource: Sendable {
    func outline(bookID: String) async throws(BookTextError) -> BookOutline
    func chapter(bookID: String, index: Int) async throws(BookTextError) -> PreparedChapter
    func changes() async -> AsyncStream<BookTextChange>
}
