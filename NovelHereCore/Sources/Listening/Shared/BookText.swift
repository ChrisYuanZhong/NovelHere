import CoreModel
import Foundation
import ListeningContracts
import TTSPlanning

// What the listening layer reads of a book: its outline, and one chapter at a time with its
// sentences and their TTS text. `BookLibrary` implements `BookTextSource`; the scheduler and
// the coordinator read through it, so all three agree on sentence indices: an index is a
// position in `PreparedChapter.sentences`, which only the shown text decides: the stored text
// with the book's text replacements applied (decision 121), split into sentences. Pronunciation
// rules change TTS text only. What is persisted, and what crosses from one component to
// another, is in STORED coordinates (`TTSSentence.storedRange`, `PreparedChapter.offsets`).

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
    /// The request was given up while the chapter still waited for the book's text
    /// replacements or pronunciations (decision 121: a rule has no time limit, so that wait
    /// may last): the
    /// caller's task was canceled, so nobody waits for this answer any more. Nothing is
    /// wrong with the book, and asking again waits again.
    case replacementsUnfinished
}

/// What changed in the text a `BookTextSource` serves. Readers that keep prepared chapters
/// drop the ones named and fetch them again.
public enum BookTextChange: Sendable, Equatable {
    /// Replacement rules changed: the TTS text of the named book's chapters (nil: of every
    /// book) may differ. Sentence indices do not change.
    case rulesChanged(bookID: String?)
    /// The SHOWN text of the named book's chapters (nil: of every book) changed, because its
    /// text replacements did (decision 121): the text, the sentences, their ranges and their
    /// indices may all differ, and so may the TTS text. The stored text, the outline, the
    /// chapter hashes and everything in stored coordinates did not change.
    case textChanged(bookID: String?)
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

    public init(_ record: ChapterSummary) {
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
    public var pdfNavigation: PDFNavigation?
    /// In index order, 0..<chapterCount.
    public var chapters: [ChapterOutline]

    public init(bookID: String, metadata: BookMetadata, format: BookFormat, toc: [TOCEntry], chapters: [ChapterOutline]) {
        self.bookID = bookID
        self.metadata = metadata
        self.format = format
        self.toc = toc
        self.chapters = chapters
    }

    public init(_ book: BookRecord, chapters: [ChapterSummary]) {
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

/// One chapter ready for listening: its shown text (the stored text with the book's text
/// replacements applied, decision 121), its sentences (`SentenceSplitter`) and their TTS text
/// (`TTSTextPipeline`: the frozen built-in rules, then the user's pronunciation rules for
/// this book).
///
/// Made by `BookLibrary` (cached there with bounded memory) and by tests. A value: a reader
/// may keep it as long as no `BookTextChange` names its book.
public struct PreparedChapter: Sendable {
    public let bookID: String
    public let index: Int
    /// The stored title: titles are not replaced (decision 121).
    public let title: String
    /// The shown text: what highlight ranges, seek units and `TTSSentence.sentence` ranges
    /// point into. Persisted positions do not: they point into the stored text (`offsets`).
    public let text: String
    /// `ChapterRecord.textHash`: the hash of the STORED text, whatever the rules.
    public let textHash: String
    /// How `text` relates to the stored text; the identity for a chapter no text replacement
    /// changed.
    public let offsets: OffsetMap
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
    /// the enabled pronunciation ("仅朗读") rules that are global or belong to `bookID`, in
    /// the user's order. Text ("显示 + 朗读") rules are not in it: they are applied to the
    /// whole chapter before it is split (`TextReplacer`, decision 121), and applying them
    /// again per sentence would replace twice.
    public static func pipeline(rules: [ReplacementRule], bookID: String) -> TTSTextPipeline {
        TTSTextPipeline(rules: rules, bookID: bookID)
    }

    /// Splits `content.text`, the SHOWN text, and runs the pipeline over every sentence
    /// (`preparedSentences`). `offsets` is the map of that text to the stored text; nil for
    /// a chapter shown as stored.
    ///
    /// Runs to its end whatever happens to the task: a regex pronunciation rule has no time
    /// limit (decision 121). `preparedUnlessCancelled` is for whoever must be able to give
    /// the work up.
    public init(
        bookID: String, index: Int, content: ChapterContent, textHash: String, pipeline: TTSTextPipeline,
        offsets: OffsetMap? = nil, splitter: SentenceSplitter = SentenceSplitter()
    ) {
        self.init(
            bookID: bookID, index: index, content: content, textHash: textHash, offsets: offsets,
            sentences: Self.preparedSentences(of: content, pipeline: pipeline, offsets: offsets, splitter: splitter))
    }

    /// A chapter of sentences already prepared from `content`.
    private init(
        bookID: String, index: Int, content: ChapterContent, textHash: String, offsets: OffsetMap?,
        sentences: [TTSSentence]
    ) {
        self.bookID = bookID
        self.index = index
        title = content.title
        text = content.text
        self.textHash = textHash
        self.offsets = offsets ?? .identity(length: content.text.utf16.count)
        isFrontMatter = content.isFrontMatter
        self.sentences = sentences
        titleSentences = Self.leadingHeading(sentences, styleRuns: content.styleRuns)
    }

    /// `init(bookID:index:shown:textHash:pipeline:splitter:)`, given up when the current task
    /// is canceled (decision 121; `TTSTextPipeline.prepareUnlessCancelled`): the same chapter
    /// whenever it ends. `BookLibrary` prepares with this one, off its actor, in a task it
    /// cancels when the book's rules change or nobody waits for the chapter any more.
    public static func preparedUnlessCancelled(
        bookID: String, index: Int, shown: ShownChapter, textHash: String, pipeline: TTSTextPipeline,
        splitter: SentenceSplitter = SentenceSplitter()
    ) throws(CancellationError) -> PreparedChapter {
        let content = shown.content
        let sentences = try pipeline.prepareUnlessCancelled(
            splitter.sentences(in: content.text), in: content.text, offsets: shown.offsets)
        return PreparedChapter(
            bookID: bookID, index: index, content: content, textHash: textHash, offsets: shown.offsets,
            sentences: sentences)
    }

    /// Prepares a chapter the text replacements were already applied to (`BookLibrary` keeps
    /// the shown chapter for the reader and prepares from the same one, so both show one
    /// text). `textHash` is the stored text's.
    public init(
        bookID: String, index: Int, shown: ShownChapter, textHash: String, pipeline: TTSTextPipeline,
        splitter: SentenceSplitter = SentenceSplitter()
    ) {
        self.init(
            bookID: bookID, index: index, content: shown.content, textHash: textHash, pipeline: pipeline,
            offsets: shown.offsets, splitter: splitter)
    }

    /// Prepares a STORED chapter under `rules` (every rule of the user, as
    /// `ReplacementRuleSource` returns them) the way `BookLibrary` does: the book's text
    /// replacements over the whole chapter (`TextReplacer`), then
    /// the split, then the pipeline of its pronunciation rules. For the fakes of tests and
    /// for comparing a chapter under two lists of rules.
    public init(
        bookID: String, index: Int, stored content: ChapterContent, textHash: String, rules: [ReplacementRule],
        splitter: SentenceSplitter = SentenceSplitter()
    ) {
        self.init(
            bookID: bookID, index: index, shown: TextReplacer(rules: rules, bookID: bookID).apply(to: content),
            textHash: textHash, pipeline: Self.pipeline(rules: rules, bookID: bookID), splitter: splitter)
    }

    /// What `sentences` is for a chapter whose shown content is `content`, prepared with
    /// `pipeline`; `offsets` (nil: shown as stored) gives each sentence its `storedRange`.
    public static func preparedSentences(
        of content: ChapterContent, pipeline: TTSTextPipeline, offsets: OffsetMap? = nil,
        splitter: SentenceSplitter = SentenceSplitter()
    ) -> [TTSSentence] {
        pipeline.prepare(splitter.sentences(in: content.text), in: content.text, offsets: offsets)
    }

    /// What `sentences` is for the STORED chapter `content` of book `bookID` under `rules`
    /// (text replacements, split, pronunciations: as `init(bookID:index:stored:textHash:rules:)`).
    /// The facade calls it to compare the sentences under the rules in effect with those
    /// under a change of them, before the change is saved (PLAN 6.2).
    public static func preparedSentences(
        ofStored content: ChapterContent, rules: [ReplacementRule], bookID: String,
        splitter: SentenceSplitter = SentenceSplitter()
    ) -> [TTSSentence] {
        let shown = TextReplacer(rules: rules, bookID: bookID).apply(to: content)
        return preparedSentences(
            of: shown.content, pipeline: pipeline(rules: rules, bookID: bookID), offsets: shown.offsets, splitter: splitter)
    }

    /// `preparedSentences(ofStored:rules:bookID:splitter:)`, given up when the current task is
    /// canceled (decision 121): in the text rules (`TextReplacer.applyUnlessCancelled`) and
    /// in the pronunciations (`TTSTextPipeline.prepareUnlessCancelled`). The same sentences
    /// whenever it ends.
    public static func preparedSentencesUnlessCancelled(
        ofStored content: ChapterContent, rules: [ReplacementRule], bookID: String,
        splitter: SentenceSplitter = SentenceSplitter()
    ) throws(CancellationError) -> [TTSSentence] {
        let shown = try TextReplacer(rules: rules, bookID: bookID).applyUnlessCancelled(to: content)
        return try pipeline(rules: rules, bookID: bookID).prepareUnlessCancelled(
            splitter.sentences(in: shown.content.text), in: shown.content.text, offsets: shown.offsets)
    }

    /// The sentences as playback and planning use them: with `speakingTitle` false the
    /// title sentences are skipped (empty TTS text), so they are neither bought nor played.
    /// The scheduler and the coordinator both read the setting from `ListeningDemand` and
    /// call this, so they skip the same sentences.
    public func sentences(speakingTitle: Bool) -> [TTSSentence] {
        guard !speakingTitle, !titleSentences.isEmpty else { return sentences }
        var result = sentences
        for index in titleSentences {
            result[index] = sentences[index].skipped()
        }
        return result
    }

    /// The sentence a position in the SHOWN text belongs to: the one whose range holds
    /// `utf16Offset`; for an offset between sentences (a "\n") or past the last one, the
    /// next sentence or else the last. Nil for a chapter without sentences.
    public func sentenceIndex(containing utf16Offset: Int) -> Int? {
        sentences.lazy.map(\.sentence).index(containing: utf16Offset)
    }

    // MARK: - Stored coordinates (decision 121)

    /// The sentence a position in the STORED text belongs to (a persisted listening or
    /// reading position, a bookmark, a download's start). Nil for a chapter without
    /// sentences.
    ///
    /// It is the inverse of what is persisted for a sentence, `storedOffset(ofSentence:)`:
    /// the last sentence that starts at or before `utf16Offset` and holds it (the first of
    /// them, when several start at one place); for an offset no such sentence holds (text
    /// deleted between two sentences, a "\n", a place past the end), the next sentence or
    /// else the last.
    ///
    /// For a chapter shown as stored this is `sentenceIndex(containing:)`, and so it is
    /// wherever the sentences' stored ranges are apart. Where a replacement holds a sentence
    /// end, the sentence that ends in it and the one that starts in it both reach over the
    /// replaced stored text; a position there is the sentence that STARTS there, so that the
    /// place saved for a sentence opens at that sentence and not at the one before it
    /// (decision 121). A position inside deleted text is the sentence after the deletion.
    /// Every site that turns a stored offset into a sentence goes through this one rule, so
    /// they agree.
    public func sentenceIndex(containingStored utf16Offset: Int) -> Int? {
        Self.sentenceIndex(in: sentences, containingStored: utf16Offset)
    }

    /// `sentenceIndex(containingStored:)` over sentences held without their chapter (those of
    /// `sentences(speakingTitle:)` keep the stored ranges).
    public static func sentenceIndex(in sentences: [TTSSentence], containingStored utf16Offset: Int) -> Int? {
        guard !sentences.isEmpty else { return nil }
        return min(firstSentence(in: sentences, fromStored: utf16Offset, range: \.storedRange), sentences.count - 1)
    }

    /// `sentenceIndex(containingStored:)` over the sentences' stored ranges alone, in text
    /// order (each the stored text of a shown sentence, `OffsetMap.stored(fromShown:)`, as
    /// `TTSSentence.storedRange` is): for a caller that splits a shown chapter itself (the
    /// reader, for the sentence a stored listening place names), so it finds the sentence
    /// the coordinator and the scheduler find for that place.
    public static func sentenceIndex(inStoredRanges ranges: [Range<Int>], containingStored utf16Offset: Int) -> Int? {
        guard !ranges.isEmpty else { return nil }
        return min(firstSentence(in: ranges, fromStored: utf16Offset, range: \.self), ranges.count - 1)
    }

    /// The sentences that lie in the STORED range `start..<end` of the chapter (a download's
    /// range, a piece's): from the sentence `start` belongs to up to, not including, the
    /// first one that begins at or after `end`. Nil for `start` is the chapter's start, nil
    /// for `end` its end. Empty, at the first sentence after `start`, when none does.
    ///
    /// The lower bound is the rule of `sentenceIndex(containingStored:)`, so a range that
    /// starts at a persisted position starts with that position's sentence, and the range up
    /// to a sentence's persisted start and the range from it on share no sentence. Where the
    /// sentences' stored ranges are apart, the stored range of some sentences
    /// (`storedRange(ofSentences:)`) gives back exactly those.
    public func sentenceRange(fromStored start: Int?, toStored end: Int?) -> Range<Int> {
        Self.sentenceRange(in: sentences, fromStored: start, toStored: end)
    }

    /// `sentenceRange(fromStored:toStored:)` over sentences held without their chapter.
    public static func sentenceRange(in sentences: [TTSSentence], fromStored start: Int?, toStored end: Int?) -> Range<Int> {
        let lower = start.map { firstSentence(in: sentences, fromStored: $0, range: \.storedRange) } ?? 0
        let upper = end.map { end in firstIndex(in: sentences) { $0.storedRange.lowerBound >= end } } ?? sentences.count
        return lower..<max(lower, upper)
    }

    /// The rule of `sentenceIndex(containingStored:)`, not limited to the last sentence:
    /// `sentences.count` for an offset at or past the end of the last one.
    /// `range` is a sentence's stored range.
    private static func firstSentence<Element>(
        in sentences: [Element], fromStored offset: Int, range: KeyPath<Element, Range<Int>>
    ) -> Int {
        // The sentences that start at or before the offset are a prefix; `last` ends it.
        let after = firstIndex(in: sentences) { $0[keyPath: range].lowerBound > offset }
        guard after > 0 else { return 0 }
        let last = sentences[after - 1][keyPath: range]
        // Ends are in order too: when the last of them does not hold the offset, none does.
        guard offset < last.upperBound else { return after }
        return firstIndex(in: sentences) { $0[keyPath: range].lowerBound >= last.lowerBound }
    }

    /// The STORED range sentences `range` cover together: from the first one's start to the
    /// last one's end. Nil for an empty range or one outside the chapter.
    public func storedRange(ofSentences range: Range<Int>) -> Range<Int>? {
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= sentences.count else { return nil }
        let lower = sentences[range.lowerBound].storedRange.lowerBound
        return lower..<max(lower, sentences[range.upperBound - 1].storedRange.upperBound)
    }

    /// Where sentence `index` starts in the STORED text: what is persisted for a place at
    /// that sentence. Nil for an index outside the chapter.
    public func storedOffset(ofSentence index: Int) -> Int? {
        sentences.indices.contains(index) ? sentences[index].storedRange.lowerBound : nil
    }

    /// The first index `holds` is true for, or `sentences.count`; `holds` must be false for
    /// a prefix of the sentences and true for the rest, which both bounds of `storedRange`
    /// give, being in order from one sentence to the next.
    private static func firstIndex<Element>(in sentences: [Element], where holds: (Element) -> Bool) -> Int {
        var low = 0
        var high = sentences.count
        while low < high {
            let middle = low + (high - low) / 2
            if holds(sentences[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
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
///   until a `BookTextChange.textChanged`, `.bookReplaced` or `.bookRemoved` names its book
///   (or `.textChanged` names every book); only TTS text may change, after `.rulesChanged`.
/// - A chapter's `textHash`, the outline and every stored offset stay the same across
///   `.rulesChanged` and `.textChanged`.
/// - Calls may be made from any task at any time, also while an import runs; they do not
///   wait for an import.
/// - `changes()` returns a new stream on every call, which gets every change made after the
///   call returned.
/// - `chapter` has no time limit: it waits for the book's text replacements and for its
///   pronunciations however long they take (decision 121). A caller that no longer wants the chapter cancels its task:
///   the call then throws `.replacementsUnfinished` at once, and the work stops when nobody
///   else waits for that chapter. A caller that must not be held (the coordinator's gate,
///   the scheduler's planning) reads in a task of its own and stops waiting for it.
/// - `chapter(bookID:index:urgency:)` says who waits (`ChapterUrgency`). The chapters that a
///   rule holds up are made a few at a time, and the less urgent give way to the more
///   urgent: a caller says `.interactive` only for what a person waits for now.
///   `chapter(bookID:index:)` is `.interactive`.
public protocol BookTextSource: Sendable {
    func outline(bookID: String) async throws(BookTextError) -> BookOutline
    func chapter(bookID: String, index: Int) async throws(BookTextError) -> PreparedChapter
    func chapter(bookID: String, index: Int, urgency: ChapterUrgency) async throws(BookTextError) -> PreparedChapter
    func changes() async -> AsyncStream<BookTextChange>
}

extension BookTextSource {
    /// A source whose chapters are made at once has no use for the urgency.
    public func chapter(bookID: String, index: Int, urgency: ChapterUrgency) async throws(BookTextError) -> PreparedChapter {
        try await chapter(bookID: bookID, index: index)
    }
}

/// Who waits for a chapter (decision 121). A rule has no time limit, so a chapter may be
/// made for as long as its book's rules take, and only a few are made at once
/// (`BookLibrary`): while a more urgent chapter waits for its turn, a less urgent one that
/// is being made gives way, is made again afterwards, and its request goes on waiting. A
/// chapter several requests wait for is as urgent as the most urgent of them.
public enum ChapterUrgency: Int, Sendable, Hashable, Comparable, CaseIterable {
    /// Nobody waits for this chapter in particular: a download, its plan and its estimate.
    case background
    /// Listening will need it: the scheduler's planning for the book being listened to.
    case readAhead
    /// A person waits for it now: the reader's page, a search, a bookmark's line, what
    /// playback opens or moves to.
    case interactive

    public static func < (first: ChapterUrgency, second: ChapterUrgency) -> Bool {
        first.rawValue < second.rawValue
    }
}
