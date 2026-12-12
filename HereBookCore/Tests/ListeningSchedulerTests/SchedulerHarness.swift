@testable import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import ListeningTestSupport
import Storage
import Synchronization
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

/// The fixtures: real Azure audio (`A_80_run1.mp3`, 80 characters of Lu Xun's 故乡, public
/// domain, the text in `A_80_run1.txt`) and more of the same story for book text.
enum Fixture {
    static let directory = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
    static let audio = try! Data(contentsOf: directory.appendingPathComponent("A_80_run1.mp3"))
    /// The text the audio speaks.
    static let audioText = try! String(contentsOf: directory.appendingPathComponent("A_80_run1.txt"), encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    /// Paragraphs of the story, the one the audio speaks among them.
    static let paragraphs = try! String(contentsOf: directory.appendingPathComponent("luxun-guxiang.txt"), encoding: .utf8)
        .split(separator: "\n").map(String.init).filter { !$0.isEmpty }

    /// Seconds of `audio` (674 frames of 24 ms).
    static let audioSeconds = 16.176
    /// The first five frames of `audio`: 0.12 s of the silence Azure puts in front of every
    /// answer (the file has no tag; every frame is 144 bytes). A whole answer, silent and
    /// short, which decision 81 plays like any other.
    static let silence = audio.prefix(5 * 144)

    /// The audio repeated `copies` times: a longer response that still ends the way a
    /// whole answer does (every copy ends in Azure's trailing silence). MP3 frames are
    /// independent, so the bytes of several whole answers decode as one longer one.
    static func audio(copies: Int) -> Data {
        var data = Data()
        for _ in 0..<max(copies, 1) { data.append(audio) }
        return data
    }
}

/// The book every test reads: chapter 0 begins with the paragraph the audio speaks.
enum TestBook {
    static let id = "6a7c2a4e-5b7e-4c55-9d43-1f6f1b7e0c01"

    /// `chapterCount` chapters of the story; chapter 0 starts with the audio's paragraph,
    /// then "我冒了严寒……" so that a first piece at 1.5x is exactly the audio's text.
    static func chapters(count: Int = 4, repeats: Int = 3) -> [ChapterContent] {
        let rest = Fixture.paragraphs.filter { $0 != Fixture.audioText }
        let body = Array(repeating: rest, count: repeats).flatMap { $0 }
        return (0..<count).map { index in
            let paragraphs = index == 0 ? [Fixture.audioText] + body : body
            return ChapterContent(title: "第\(index + 1)节", text: paragraphs.joined(separator: "\n"))
        }
    }
}

enum Configs {
    static let azureA = AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural", maxRequestCharacters: 300)
    static let azureB = AzureVoiceConfig(region: "eastus", voice: "zh-CN-YunxiNeural", maxRequestCharacters: 300)
    static let a = SchedulerConfig(id: "a", azure: azureA, tier: .f0, keyFingerprint: "fp-a")
    static let b = SchedulerConfig(id: "b", azure: azureB, tier: .f0, keyFingerprint: "fp-b")

    /// `config` with another first request size (design-2 §2.1).
    static func withFirstRequestSize(_ size: Int, _ config: SchedulerConfig) -> SchedulerConfig {
        var config = config
        config.firstRequestSize = size
        return config
    }

    /// `azure` as the scheduler sends it at `rate` (the roster's prosody rate).
    static func atRate(_ rate: Double, _ azure: AzureVoiceConfig) -> AzureVoiceConfig {
        ConfigRoster.voice(azure, at: rate)
    }
}

/// A real `SynthesisScheduler` over a real `AudioStore` in a temporary directory, Storage's
/// in-memory database, an in-memory book, and the scripted network of `ScriptedParts`.
final class SchedulerHarness: Sendable {
    let clock: ManualListeningClock
    let dates: ManualDateSource
    let database: StorageDatabase
    let root: URL
    let store: AudioStore
    let text: InMemoryBookText
    let provider: ScriptedProvider
    let probe: ScriptedProbe
    let monitor: ScriptedPathMonitor
    let diagnostics = InMemoryDiagnostics()
    let successes = SuccessRecorder()
    let scheduler: SynthesisScheduler
    /// The download runner's stop flag (design-3 §5.3).
    let stopFlag = DownloadStopFlag()
    /// What the free-space reading returns; nil: unknown.
    let freeSpace = FreeSpace()
    let seenPieces = Mutex<[Int: (chapter: Int, range: Range<Int>)]>([:])

    /// - Parameter sharing: a harness whose clocks, database, audio directory and book
    ///   this one takes over, as a relaunched app would.
    /// - Parameter audioRoot: where the store keeps its files; a temporary directory when nil.
    /// - Parameter files: the store's file system steps, for a test that makes some fail.
    /// - Parameter index: the store's index, made from the database's (to count or refuse
    ///   what the store asks of it).
    /// - Parameter bookText: what the scheduler reads the book through, made from `text`
    ///   (to hold a read).
    init(
        chapters: [ChapterContent] = TestBook.chapters(), path: NetworkPathReport? = .wifi,
        sharing earlier: SchedulerHarness? = nil, audioRoot: URL? = nil, files: PosixFiles = PosixFiles(),
        gatePolicy: CloudGate<String>.Policy = CloudGate<String>.Policy(),
        index: (any AudioPieceIndex) -> any AudioPieceIndex = { $0 },
        bookText: (InMemoryBookText) -> any BookTextSource = { $0 }
    ) throws {
        clock = earlier?.clock ?? ManualListeningClock(start: 1_000)
        dates = earlier?.dates ?? ManualDateSource(Date(timeIntervalSince1970: 1_800_000_000))
        root = earlier?.root ?? audioRoot ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("hb-scheduler-\(UUID().uuidString)", isDirectory: true)
        database = try earlier?.database ?? StorageDatabase(inMemoryWith: dates)
        text = earlier?.text ?? InMemoryBookText()
        store = AudioStore(
            root: root, index: index(database.audioPieces), diagnostics: diagnostics, dates: dates, files: files)
        provider = ScriptedProvider(clock: clock)
        probe = ScriptedProbe(clock: clock)
        monitor = ScriptedPathMonitor(path)
        var health = ProviderHealth.Configuration()
        health.cooldownJitterFraction = 0
        let freeSpace = self.freeSpace
        scheduler = SynthesisScheduler(SynthesisScheduler.Dependencies(
            provider: provider, probe: probe, pathMonitor: monitor, audioStore: store, bookText: bookText(text),
            usageStore: database.usage, linkMemory: database.linkMemory, configSuccess: successes,
            diagnostics: diagnostics, clock: clock, dates: dates, gatePolicy: gatePolicy, healthConfiguration: health,
            downloadStopFlag: stopFlag, freeSpace: { freeSpace.bytes }))
        if earlier == nil { try addBook(TestBook.id, chapters: chapters) }
    }

    /// A book in the library: its text, its row and its chapters' rows.
    func addBook(_ id: String, chapters: [ChapterContent]) throws {
        text.add(bookID: id, metadata: BookMetadata(title: "故乡"), chapters: chapters)
        var offset = 0
        let records = chapters.enumerated().map { index, content in
            defer { offset += Data(content.text.utf8).count }
            return ChapterRecord(bookID: id, index: index, content: content, byteOffset: offset)
        }
        try database.books.insert(
            BookRecord(
                id: id, metadata: BookMetadata(title: "故乡"), format: .txt, sourceFileName: "source.txt",
                toc: [], chapterCount: chapters.count, importedAt: dates.now()),
            chapters: records)
    }

    /// Deletes a book as the facade does: the scheduler forgets it, the store removes its
    /// audio (open sinks too), then its row goes.
    func deleteBook(_ id: String) async throws {
        await scheduler.forgetBook(id)
        try await store.removeBook(id)
        try database.books.deleteBook(id: id)
        await settle()
    }

    func removeFiles() {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Driving

    func start(
        _ configs: [SchedulerConfig] = [Configs.a], settings: SchedulerSettings = SchedulerSettings()
    ) async {
        await scheduler.setConfigs(configs)
        await scheduler.setSettings(settings)
        await scheduler.start()
        await waitForPathReports(monitor.monitorsCreated > 0 && monitor.hasCurrent ? 1 : 0)
        await settle()
    }

    /// The listener at `sentence` of `chapter` of `book`, as the coordinator would say it.
    func listen(
        _ activity: ListeningActivity, at sentence: Int, chapter: Int = 0, book: String = TestBook.id,
        generation: UInt64 = 1, stayed: TimeInterval = 0, played: TimeInterval = 0, rate: Double = 1,
        speeds: [String: Double] = [:], voice: VoicePreference = .automatic, previousSentence: Bool = false,
        ramp: Ramp? = nil
    ) async {
        await scheduler.update(ListeningDemand(
            bookID: book, playhead: SentencePosition(chapterIndex: chapter, sentenceIndex: sentence),
            playedSecondsInSentence: played, activity: activity, rate: rate, speeds: speeds, stayedSeconds: stayed,
            seekGeneration: generation, previousSentenceRequested: previousSentence, voice: voice, ramp: ramp))
        await settle()
    }

    /// Moves the clock and does what is due, as the timer task would.
    func advance(to time: TimeInterval) async {
        clock.advance(to: time)
        await scheduler.runDueWork()
        await settle()
    }

    func advance(by seconds: TimeInterval) async {
        await advance(to: clock.now() + seconds)
    }

    func trigger(_ trigger: SchedulerTrigger) async {
        let reports = await scheduler.pathReportsHandled
        let monitors = monitor.monitorsCreated
        await scheduler.trigger(trigger)
        if monitor.monitorsCreated > monitors, monitor.hasCurrent { await waitForPathReports(reports + 1) }
        await settle()
    }

    func report(_ report: NetworkPathReport) async {
        let reports = await scheduler.pathReportsHandled
        monitor.report(report)
        await waitForPathReports(reports + 1)
        await settle()
    }

    /// Delivers events to request `index` and lets the scheduler handle them.
    func answer(_ index: Int, with events: [SynthesisEvent]) async {
        provider.deliver(events, to: index)
        await settle()
    }

    /// Returns when everything delivered so far has been handled.
    func settle() async {
        for _ in 0..<3 {
            await scheduler.idle()
            for _ in 0..<20 { await Task.yield() }
        }
        await scheduler.idle()
    }

    private func waitForPathReports(_ count: Int) async {
        for _ in 0..<10_000 {
            if await scheduler.pathReportsHandled >= count { break }
            await Task.yield()
        }
        await settle()
    }

    // MARK: - Reading

    var requests: [ScriptedProvider.Sent] { provider.requests }
    var checks: [ScriptedProbe.Check] { probe.checks }

    /// The test configs by host (each test config has a host of its own).
    func configID(forHost host: HostKey) -> String? {
        [Configs.a, Configs.b].first { $0.azure.map { HostKey($0.host) } == host }?.id
    }

    func sentences(chapter: Int = 0) async throws -> [TTSSentence] {
        try await text.chapter(bookID: TestBook.id, index: chapter).sentences(speakingTitle: true)
    }

    /// The chapter and sentences request `index` asked for, while it is in flight.
    func piece(of index: Int) async -> (chapter: Int, range: Range<Int>)? {
        let requests = self.requests
        guard requests.indices.contains(index) else { return nil }
        let id = requests[index].request.id
        guard let flight = await scheduler.flights.values.first(where: { $0.requestID == id }) else { return nil }
        return (flight.chapter.chapterIndex, flight.piece.sentenceRange)
    }

    func requestDiagnostics() -> [RequestDiagnostic] {
        diagnostics.events.compactMap { if case .request(let request) = $0 { request } else { nil } }
    }

    func checkDiagnostics() -> [CheckDiagnostic] {
        diagnostics.events.compactMap { if case .check(let check) = $0 { check } else { nil } }
    }

    func link() async -> LinkStatus {
        await scheduler.linkStatus()
    }
}

// MARK: - Downloads (design-3 §6)

extension Configs {
    /// `azure` frozen for a download at `speed`, as `downloadVoice.synthesis` stores it.
    static func frozen(_ azure: AzureVoiceConfig, speed: Double) -> AzureVoiceConfig {
        ConfigRoster.voice(azure, at: speed)
    }

    static func frozenJSON(_ azure: AzureVoiceConfig) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try! encoder.encode(azure), as: UTF8.self)
    }

    /// The download voice of `config` frozen at `speed`.
    static func downloadVoice(
        _ config: SchedulerConfig, speed: Double = 1, from: TextPosition = TextPosition(chapterIndex: 0, utf16Offset: 0),
        reason: DownloadVoiceReason = .start, edit: (inout AzureVoiceConfig) -> Void = { _ in }
    ) -> DownloadVoice {
        var azure = frozen(config.azure!, speed: speed)
        edit(&azure)
        return DownloadVoice(
            configID: config.id, displayName: config.azure!.voice, synthesis: frozenJSON(azure),
            fingerprint: azure.fingerprint, from: from, reason: reason)
    }
}

/// Every `DownloadEvent` the scheduler sends after `start()`.
final class DownloadEventRecorder: Sendable {
    private let recorded = Mutex<[DownloadEvent]>([])
    private let task = Mutex<Task<Void, Never>?>(nil)

    func start(_ scheduler: SynthesisScheduler) async {
        let stream = await scheduler.downloadEvents()
        task.withLock {
            $0 = Task { [self] in
                for await event in stream { recorded.withLock { $0.append(event) } }
            }
        }
    }

    var events: [DownloadEvent] { recorded.withLock { $0 } }

    var stored: [(cursor: TextPosition?, characters: Int, counted: Int, bytes: Int)] {
        events.compactMap {
            if case .stored(_, let cursor, let characters, let counted, let bytes, _) = $0 {
                (cursor, characters, counted, bytes)
            } else { nil }
        }
    }

    var waits: [DownloadWait] {
        events.compactMap { if case .waiting(_, let wait, _) = $0 { wait } else { nil } }
    }

    /// The wait the runner was last told of, unless `.running` came after it.
    var lastWait: DownloadWait? {
        for event in events.reversed() {
            switch event {
            case .waiting(_, let wait, _): return wait
            case .running: return nil
            case .covered, .needsVoice, .stored: continue
            }
        }
        return nil
    }

    var coveredCount: Int { events.count { if case .covered = $0 { true } else { false } } }

    var needsVoice: [(configID: String, reason: DownloadVoiceReason)] {
        events.compactMap { if case .needsVoice(_, let id, let reason) = $0 { (id, reason) } else { nil } }
    }

    func stop() {
        task.withLock { $0?.cancel() }
    }
}

extension SchedulerHarness {
    static let downloadID = DownloadID(rawValue: "download-1")

    /// A download of the test book from `start` to `end` with `voice`.
    func downloadDemand(
        id: DownloadID = SchedulerHarness.downloadID, voice: DownloadVoice = Configs.downloadVoice(Configs.a),
        start: TextPosition = TextPosition(chapterIndex: 0, utf16Offset: 0),
        end: TextPosition, cursor: TextPosition? = nil, speed: Double = 1, allowsCellular: Bool = false,
        taskAttached: Bool = false, inBackground: Bool = false, fingerprints: Set<VoiceFingerprint> = [],
        book: String = TestBook.id
    ) -> DownloadDemand {
        DownloadDemand(
            id: id, bookID: book, start: start, end: end, cursor: cursor ?? start, speaksChapterTitles: true,
            skipsFrontMatter: false, voice: voice, speed: speed, fingerprints: fingerprints.union([voice.fingerprint]),
            allowsCellular: allowsCellular, isTaskAttached: taskAttached, isInBackground: inBackground)
    }

    /// The end of chapter `chapter` of the test book (exclusive), as a download end: a
    /// position in the stored text, as every download position is (decision 121).
    func endOfChapter(_ chapter: Int) async throws -> TextPosition {
        let sentences = try await sentences(chapter: chapter)
        return TextPosition(chapterIndex: chapter, utf16Offset: sentences.last!.storedRange.upperBound)
    }

    /// A position just after sentence `sentence` of `chapter`, in the stored text.
    func position(after sentence: Int, chapter: Int = 0) async throws -> TextPosition {
        let sentences = try await sentences(chapter: chapter)
        return TextPosition(chapterIndex: chapter, utf16Offset: sentences[sentence].storedRange.upperBound)
    }

    func setDownload(_ demand: DownloadDemand?) async {
        await scheduler.setDownload(demand)
        await settle()
    }

    /// Real Azure audio about as long as `request`'s text at its speed (0.2 s per character
    /// at 1×), so the real analysis runs.
    static func audio(for request: SynthesisRequest) -> Data {
        let speed = request.config.serverRate.flatMap(Double.init) ?? 1
        let seconds = Double(request.text.count) * SynthesisSeeds.audioSecondsPerCharacter / speed
        return Fixture.audio(copies: max(1, Int((seconds / Fixture.audioSeconds).rounded())))
    }

    /// Answers every request sent so far and not answered yet (`answer`: a whole 200 by
    /// default; nil leaves it unanswered), after `latency` seconds each, and lets the
    /// scheduler act on it; repeats until nothing new was sent for `quiet` seconds or `until`
    /// is reached. Returns the indices answered.
    @discardableResult
    func answerDownloads(
        from first: inout Int, until end: TimeInterval, latency: TimeInterval = 1, quiet: TimeInterval = 90,
        answer: (Int, SynthesisRequest) -> [SynthesisEvent]? = { _, request in
            Responses.whole(SchedulerHarness.audio(for: request), chunks: 3)
        }
    ) async -> [Int] {
        var answered: [Int] = []
        var quietSince = clock.now()
        while clock.now() < end {
            let requests = self.requests
            if first < requests.count {
                quietSince = clock.now()
                let batch = Array(first..<requests.count)
                first = requests.count
                await notePieces()
                await advance(by: latency)
                for index in batch {
                    if let events = answer(index, requests[index].request) {
                        provider.deliver(events, to: index)
                        answered.append(index)
                    }
                }
                await settle()
            } else {
                if clock.now() - quietSince >= quiet { break }
                await advance(by: 1)
            }
        }
        return answered
    }

    /// The chapter and sentences of every request seen by `answerDownloads` (or `notePieces`).
    var piecesByRequest: [Int: (chapter: Int, range: Range<Int>)] { seenPieces.withLock { $0 } }

    /// Records the chapter and sentences of the requests in flight now.
    func notePieces() async {
        for index in requests.indices where seenPieces.withLock({ $0[index] == nil }) {
            if let piece = await piece(of: index) { seenPieces.withLock { $0[index] = piece } }
        }
    }

    /// True when no two recorded requests of one fingerprint asked for the same sentence.
    func noSentenceBoughtTwice() -> Bool {
        var seen: [String: Set<Int>] = [:]
        let pieces = piecesByRequest
        for (index, piece) in pieces {
            let key = "\(requests[index].request.config.fingerprint.stableString)/\(piece.chapter)"
            for sentence in piece.range where !(seen[key, default: []].insert(sentence).inserted) { return false }
        }
        return true
    }
}

/// The free-space reading a test sets (bytes; nil: unknown).
final class FreeSpace: Sendable {
    private let value = Mutex<Int64?>(nil)

    var bytes: Int64? {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}

/// The database's piece index with what a test needs besides: it counts the chapter reads
/// the store makes, and refuses every change of a row while `refusesChanges` is set (an
/// index that fails the way `PieceWriteError.index` reports).
final class InstrumentedIndex: AudioPieceIndex {
    struct Counts: Sendable {
        /// `records(bookID:chapterIndex:)`.
        var chapterRecords = 0
        /// `summaries(bookID:chapterIndex:)`.
        var chapterSummaries = 0
        /// `summaries(bookID:)`, a book's or the library's.
        var bookSummaries = 0
    }

    private struct Refused: Error {}

    private let base: any AudioPieceIndex
    private let state = Mutex((counts: Counts(), refusesChanges: false))

    init(_ base: any AudioPieceIndex) {
        self.base = base
    }

    var counts: Counts { state.withLock { $0.counts } }

    var refusesChanges: Bool {
        get { state.withLock { $0.refusesChanges } }
        set { state.withLock { $0.refusesChanges = newValue } }
    }

    private func change() throws {
        if refusesChanges { throw Refused() }
    }

    func insert(_ record: PieceRecord) throws { try base.insert(record) }
    func update(_ record: PieceRecord) throws {
        try change()
        try base.update(record)
    }
    func remove(ids: [UUID]) throws {
        try change()
        try base.remove(ids: ids)
    }
    func record(id: UUID) throws -> PieceRecord? { try base.record(id: id) }
    func records(bookID: String, chapterIndex: Int) throws -> [PieceRecord] {
        state.withLock { $0.counts.chapterRecords += 1 }
        return try base.records(bookID: bookID, chapterIndex: chapterIndex)
    }
    func summaries(bookID: String?) throws -> [PieceSummary] {
        state.withLock { $0.counts.bookSummaries += 1 }
        return try base.summaries(bookID: bookID)
    }
    func summaries(bookID: String, chapterIndex: Int) throws -> [PieceSummary] {
        state.withLock { $0.counts.chapterSummaries += 1 }
        return try base.summaries(bookID: bookID, chapterIndex: chapterIndex)
    }
    func summaries(bookID: String, fingerprints: Set<VoiceFingerprint>) throws -> [PieceSummary] {
        try base.summaries(bookID: bookID, fingerprints: fingerprints)
    }
    func summaries(ids: [UUID]) throws -> [PieceSummary] { try base.summaries(ids: ids) }
    func setPinned(_ isPinned: Bool, ids: [UUID]) throws {
        try change()
        try base.setPinned(isPinned, ids: ids)
    }
    func markPlayed(ids: [UUID], at date: Date) throws {
        try change()
        try base.markPlayed(ids: ids, at: date)
    }
}
