import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import Synchronization
import Testing
import TTSPlanning
@testable import BookLibrary

// MARK: - Directories

/// A scratch directory removed when the value goes away: `Input/` for the files a test
/// imports, `Books/` for the library's root.
final class TemporaryDirectory: Sendable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nh-booklibrary-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    var input: URL { url.appendingPathComponent("Input", isDirectory: true) }
    var books: URL { url.appendingPathComponent("Books", isDirectory: true) }

    func write(_ data: Data, named name: String) throws -> URL {
        let file = input.appendingPathComponent(name)
        try data.write(to: file)
        return file
    }
}

// MARK: - Fakes

/// The user's replacement rules as a test sets them; counts loads and fails on demand.
final class TestRules: ReplacementRuleSource {
    struct LoadFailure: Error {}

    private struct State {
        var rules: [ReplacementRule] = []
        var loads = 0
        var fails = false
    }

    private let state = Mutex(State())

    func set(_ rules: [ReplacementRule]) {
        state.withLock { $0.rules = rules }
    }

    func setFailing(_ fails: Bool) {
        state.withLock { $0.fails = fails }
    }

    var loads: Int { state.withLock { $0.loads } }

    func replacementRules() async throws -> [ReplacementRule] {
        try state.withLock { state in
            state.loads += 1
            if state.fails { throw LoadFailure() }
            return state.rules
        }
    }
}

/// Rules whose first load reads the rules and then waits until the test opens the gate:
/// a load that is in flight while the rules change.
final class GatedRules: ReplacementRuleSource {
    private let rules = Mutex<(current: [ReplacementRule], loads: Int)>(([], 0))
    let started: AsyncStream<Void>
    private let startedContinuation: AsyncStream<Void>.Continuation
    private let gate: AsyncStream<Void>
    private let gateContinuation: AsyncStream<Void>.Continuation

    init() {
        (started, startedContinuation) = AsyncStream.makeStream(of: Void.self)
        (gate, gateContinuation) = AsyncStream.makeStream(of: Void.self)
    }

    func set(_ rules: [ReplacementRule]) {
        self.rules.withLock { $0.current = rules }
    }

    var loads: Int { rules.withLock { $0.loads } }

    func open() {
        gateContinuation.yield()
    }

    func replacementRules() async throws -> [ReplacementRule] {
        let (current, call) = rules.withLock { state in
            state.loads += 1
            return (state.current, state.loads)
        }
        if call == 1 {
            startedContinuation.yield()
            for await _ in gate { break }
        }
        return current
    }
}

/// Holds the library's first replacement of a chapter in flight (`BookLibrary
/// .holdReplacements`) until the test opens the gate, and counts every replacement started.
final class ReplacementGate: Sendable {
    private let count = Mutex(0)
    let started: AsyncStream<Void>
    private let startedContinuation: AsyncStream<Void>.Continuation
    private let gate: AsyncStream<Void>
    private let gateContinuation: AsyncStream<Void>.Continuation

    init() {
        (started, startedContinuation) = AsyncStream.makeStream(of: Void.self)
        (gate, gateContinuation) = AsyncStream.makeStream(of: Void.self)
    }

    /// How many replacements were started.
    var replacements: Int { count.withLock { $0 } }

    func open() {
        gateContinuation.yield()
    }

    var hold: @Sendable (ChapterKey) async -> Void {
        { _ in
            let call = self.count.withLock { count in
                count += 1
                return count
            }
            if call == 1 {
                self.startedContinuation.yield()
                for await _ in self.gate { break }
            }
        }
    }
}

/// Removes nothing; tells the test it was called, and fails on demand.
final class TestAudioRemover: BookAudioRemoving {
    struct RemovalFailure: Error {}

    private let state = Mutex<(fails: Bool, observe: (@Sendable (String) -> Void)?, calls: [String])>((false, nil, []))

    func setFailing(_ fails: Bool) {
        state.withLock { $0.fails = fails }
    }

    /// Called with the book id when the library asks for the removal, before it returns.
    func onRemove(_ observe: @escaping @Sendable (String) -> Void) {
        state.withLock { $0.observe = observe }
    }

    var calls: [String] { state.withLock { $0.calls } }

    func removeAudio(ofBook bookID: String) async throws {
        let (fails, observe) = state.withLock { state in
            state.calls.append(bookID)
            return (state.fails, state.observe)
        }
        observe?(bookID)
        if fails { throw RemovalFailure() }
    }
}

/// Storage's catalog with failures on demand, telling the test when a book's rows are
/// deleted, when a book's chapter rows are read and before a restyle is written.
final class TestCatalog: BookCatalog {
    struct InjectedFailure: Error {}

    enum Step: Hashable, Sendable {
        case insert, replace, read, delete, restyle
    }

    private struct State {
        var failing: Set<Step> = []
        var onDelete: (@Sendable (String) -> Void)?
        var onChapters: (@Sendable (String) -> Void)?
        var onRestyle: (@Sendable (String) -> Void)?
    }

    let base: BookRepository
    private let state = Mutex(State())

    init(base: BookRepository) {
        self.base = base
    }

    func setFailing(_ steps: Set<Step>) {
        state.withLock { $0.failing = steps }
    }

    func onDelete(_ observe: @escaping @Sendable (String) -> Void) {
        state.withLock { $0.onDelete = observe }
    }

    /// Called with the book id when every chapter row of a book is read, before they are.
    func onChapters(_ observe: (@Sendable (String) -> Void)?) {
        state.withLock { $0.onChapters = observe }
    }

    /// Called with the book id when a restyle is written, before it is.
    func onRestyle(_ observe: (@Sendable (String) -> Void)?) {
        state.withLock { $0.onRestyle = observe }
    }

    func restyle(bookID: String, from expectedVersion: Int, to version: Int, chapters: [ChapterRestyle]) throws -> Int? {
        state.withLock { $0.onRestyle }?(bookID)
        try check(.restyle)
        return try base.restyle(bookID: bookID, from: expectedVersion, to: version, chapters: chapters)
    }

    private func check(_ step: Step) throws {
        if state.withLock({ $0.failing.contains(step) }) { throw InjectedFailure() }
    }

    func insert(_ book: BookRecord, chapters: [ChapterRecord]) throws {
        try check(.insert)
        try base.insert(book, chapters: chapters)
    }

    func replaceContents(of book: BookRecord, chapters: [ChapterRecord], movingChapters moves: [Int: Int]) throws {
        try check(.replace)
        try base.replaceContents(of: book, chapters: chapters, movingChapters: moves)
    }

    func book(id: String) throws -> BookRecord? {
        try check(.read)
        return try base.book(id: id)
    }

    func books() throws -> [BookRecord] {
        try check(.read)
        return try base.books()
    }

    func bookIDs() throws -> Set<String> {
        try check(.read)
        return try base.bookIDs()
    }

    func bookIDs(styledBefore version: Int) throws -> [String] {
        try check(.read)
        return try base.bookIDs(styledBefore: version)
    }

    func chapter(bookID: String, index: Int) throws -> ChapterRecord? {
        try check(.read)
        return try base.chapter(bookID: bookID, index: index)
    }

    func chapters(bookID: String) throws -> [ChapterRecord] {
        state.withLock { $0.onChapters }?(bookID)
        try check(.read)
        return try base.chapters(bookID: bookID)
    }

    func chapterSummaries(bookID: String) throws -> [ChapterSummary] {
        try check(.read)
        return try base.chapterSummaries(bookID: bookID)
    }

    func deleteBook(id: String) throws {
        state.withLock { $0.onDelete }?(id)
        try check(.delete)
        try base.deleteBook(id: id)
    }
}

/// Every progress report of one import, in order.
final class ProgressLog: Sendable {
    private let reports = Mutex<[ImportProgress]>([])

    var all: [ImportProgress] { reports.withLock { $0 } }

    var handler: @Sendable (ImportProgress) -> Void {
        { report in self.reports.withLock { $0.append(report) } }
    }
}

/// A value shared with an escaping closure.
final class Locked<Value: Sendable>: Sendable {
    private let mutex: Mutex<Value>

    init(_ value: Value) {
        mutex = Mutex(value)
    }

    var value: Value { mutex.withLock { $0 } }

    func set(_ value: Value) {
        mutex.withLock { $0 = value }
    }
}

// MARK: - The library under test

/// A library on a temporary root over an in-memory database, with fakes for the rules and
/// the audio.
struct LibraryFixture {
    static let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    let directory: TemporaryDirectory
    let database: StorageDatabase
    let catalog: TestCatalog
    let rules: TestRules
    let audio: TestAudioRemover
    let dates: ManualDateSource
    let library: BookLibrary

    init(
        cacheBudgetBytes: Int = BookLibrary.defaultCacheBudgetBytes, ruleSource: (any ReplacementRuleSource)? = nil,
        concurrentReplacements: Int = BookLibrary.defaultConcurrentReplacements,
        concurrentPreparations: Int? = BookLibrary.defaultConcurrentPreparations
    ) throws {
        directory = try TemporaryDirectory()
        dates = ManualDateSource(Self.start)
        database = try StorageDatabase(inMemoryWith: dates)
        catalog = TestCatalog(base: database.books)
        rules = TestRules()
        audio = TestAudioRemover()
        library = BookLibrary(
            root: directory.books, catalog: catalog, rules: ruleSource ?? rules, audio: audio, dates: dates,
            cacheBudgetBytes: cacheBudgetBytes, concurrentReplacements: concurrentReplacements,
            concurrentPreparations: concurrentPreparations)
    }

    var root: URL { directory.books }

    /// Another library on the same root and rows, with empty caches: the next launch.
    func relaunched(
        cacheBudgetBytes: Int = BookLibrary.defaultCacheBudgetBytes,
        concurrentReplacements: Int = BookLibrary.defaultConcurrentReplacements
    ) -> BookLibrary {
        BookLibrary(
            root: directory.books, catalog: catalog, rules: rules, audio: audio, dates: dates,
            cacheBudgetBytes: cacheBudgetBytes, concurrentReplacements: concurrentReplacements)
    }

    func write(_ data: Data, named name: String) throws -> URL {
        try directory.write(data, named: name)
    }

    /// Imports a file that must be new to the library.
    func importNew(_ url: URL, options: BookImportOptions = BookImportOptions()) async throws -> BookRecord {
        let result = try await library.importBook(from: url, options: options)
        guard case .imported(let book, _) = result else {
            Issue.record("expected a new book, got \(result)")
            return result.book
        }
        return book
    }

    func directory(of bookID: String) -> URL {
        root.appendingPathComponent(bookID, isDirectory: true)
    }

    /// The directories under the root other than `importing/`.
    var bookDirectories: [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { $0 != BookFiles.stagingDirectoryName }.sorted()
    }

    /// What is under `importing/`.
    var stagedEntries: [String] {
        let staging = root.appendingPathComponent(BookFiles.stagingDirectoryName)
        return ((try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []).sorted()
    }

    /// The library holds no trace of a book: no row, no directory, nothing staged.
    func expectEmpty(sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect(try database.books.books().isEmpty, sourceLocation: sourceLocation)
        #expect(bookDirectories.isEmpty, sourceLocation: sourceLocation)
        #expect(stagedEntries.isEmpty, sourceLocation: sourceLocation)
    }
}

/// Runs an import in a task of its own, so that a test can cancel that task from the
/// progress handler without canceling itself.
func importInOwnTask(
    _ library: BookLibrary, from url: URL, options: BookImportOptions = BookImportOptions(),
    progress: @escaping @Sendable (ImportProgress) -> Void
) async -> Result<ImportResult, BookImportFailure> {
    let result = await Task {
        try await library.importBook(from: url, options: options, progress: progress)
    }.result
    // `importBook` throws nothing else.
    return result.mapError { $0 as! BookImportFailure }
}

/// Cancels the task that is running the caller.
func cancelCurrentTask() {
    withUnsafeCurrentTask { $0?.cancel() }
}

extension Result {
    var failure: Failure? {
        if case .failure(let failure) = self { return failure }
        return nil
    }
}

extension String {
    /// The UTF-16 range of the first `text` in the string.
    func utf16Range(of text: String) -> Range<Int>? {
        guard let range = range(of: text) else { return nil }
        let lower = utf16.distance(from: utf16.startIndex, to: range.lowerBound)
        return lower..<lower + text.utf16.count
    }
}

/// The first change a stream delivers.
func firstChange(of stream: AsyncStream<BookTextChange>) async -> BookTextChange? {
    var iterator = stream.makeAsyncIterator()
    return await iterator.next()
}
