@testable import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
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
    /// answer (the file has no tag; every frame is 144 bytes). A whole answer that is
    /// silent and far too short.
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

    /// - Parameter sharing: a harness whose clocks, database, audio directory and book
    ///   this one takes over, as a relaunched app would.
    /// - Parameter audioRoot: where the store keeps its files; a temporary directory when nil.
    /// - Parameter files: the store's file system steps, for a test that makes some fail.
    init(
        chapters: [ChapterContent] = TestBook.chapters(), path: NetworkPathReport? = .wifi,
        sharing earlier: SchedulerHarness? = nil, audioRoot: URL? = nil, files: PosixFiles = PosixFiles()
    ) throws {
        clock = earlier?.clock ?? ManualListeningClock(start: 1_000)
        dates = earlier?.dates ?? ManualDateSource(Date(timeIntervalSince1970: 1_800_000_000))
        root = earlier?.root ?? audioRoot ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("hb-scheduler-\(UUID().uuidString)", isDirectory: true)
        database = try earlier?.database ?? StorageDatabase(inMemoryWith: dates)
        text = earlier?.text ?? InMemoryBookText()
        store = AudioStore(root: root, index: database.audioPieces, diagnostics: diagnostics, dates: dates, files: files)
        provider = ScriptedProvider(clock: clock)
        probe = ScriptedProbe(clock: clock)
        monitor = ScriptedPathMonitor(path)
        var health = ProviderHealth.Configuration()
        health.cooldownJitterFraction = 0
        scheduler = SynthesisScheduler(SynthesisScheduler.Dependencies(
            provider: provider, probe: probe, pathMonitor: monitor, audioStore: store, bookText: text,
            usageStore: database.usage, linkMemory: database.linkMemory, configSuccess: successes,
            diagnostics: diagnostics, clock: clock, dates: dates, healthConfiguration: health))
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
        voice: VoicePreference = .automatic, previousSentence: Bool = false
    ) async {
        await scheduler.update(ListeningDemand(
            bookID: book, playhead: SentencePosition(chapterIndex: chapter, sentenceIndex: sentence),
            playedSecondsInSentence: played, activity: activity, rate: rate, stayedSeconds: stayed,
            seekGeneration: generation, previousSentenceRequested: previousSentence, voice: voice))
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
