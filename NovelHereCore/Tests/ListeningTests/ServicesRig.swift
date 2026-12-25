@testable import AudioStore
import BookLibrary
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import ListeningTestSupport
import Playback
import Storage
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import Listening
@testable import ListeningCoordinator
@testable import ListeningScheduler

/// The facade assembled from the real modules over a temporary Application Support: Storage
/// on a file, AudioStore, AudioCodec, BookLibrary, the scheduler, the coordinator and
/// Playback's renderer in offline rendering mode. Only the network (`ScriptedCloud`,
/// `ScriptedPathMonitor`, and `ScriptedOneOff` for the setup's calls), the on-device voices
/// and the app's adapters are fakes.
///
/// Time moves only when the test moves it: `step` renders that much audio, moves the
/// listening clock by as much, answers what the network has answered by then and lets
/// every part do what is due.
@MainActor
final class ServicesRig {
    let directory: URL
    let clock: ManualListeningClock
    let dates: ManualDateSource
    let secrets: InMemorySecretStore
    let cloud: ScriptedCloud
    let monitor: ScriptedPathMonitor
    /// The setup's and the editor's calls (design-2 §7.4); it counts every request.
    let oneOff = ScriptedOneOff()
    let renderer: EngineAudioRenderer
    /// The renderer watches its output (PLAN 6.9) on the listening clock, a pass after
    /// every step, as its timer does on a device.
    let watchesOutput: Bool
    /// The output stopped rendering behind the engine's back: `step` renders nothing.
    var outputIsLost = false
    let voices = ScriptedLocalVoices()
    let session = RecordingSession()
    let nowPlaying = RecordingNowPlaying()
    /// The downloads' fakes (design-3 §5.3, §5.7), with one log for the ordered stop.
    let effects = EffectLog()
    let backgroundTasks: RecordingBackgroundTasks
    let continued: FakeContinuedProcessing
    let freeSpace = FakeFreeSpace()
    let notifier = FakeNotifier()
    let stopFlag = DownloadStopFlag()
    private(set) var services: NovelHereServices!

    /// Hears what the renderer plays: called after every 50 ms of rendered output with the
    /// samples and the renderer's position at their end. Without one, `step` renders its
    /// audio in one go.
    var listener: (@MainActor (_ rendered: [Float], _ position: RenderPosition?) async -> Void)?

    /// The playhead and the play state after each step.
    private(set) var highlights: [SentencePosition] = []
    private(set) var states: [PlayState] = []
    /// The path as it was when each request and each check went out, by index.
    private(set) var pathAtRequest: [Int: NetworkPath] = [:]
    private(set) var pathAtCheck: [Int: NetworkPath] = [:]

    init(
        directory: URL? = nil, secrets: InMemorySecretStore = InMemorySecretStore(), dates: ManualDateSource? = nil,
        path: NetworkPathReport? = .wifi, watchesOutput: Bool = false
    ) {
        let clock = ManualListeningClock(start: 1_000)
        self.clock = clock
        var uptime: (@Sendable () -> TimeInterval)?
        if watchesOutput { uptime = { clock.now() } }
        renderer = EngineAudioRenderer(offlineMaximumFrameCount: 512, uptime: uptime)
        self.watchesOutput = watchesOutput
        self.directory = directory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("nh-services-\(UUID().uuidString)", isDirectory: true)
        self.secrets = secrets
        self.dates = dates ?? ManualDateSource(Date(timeIntervalSince1970: 1_800_000_000))
        cloud = ScriptedCloud(clock: clock)
        monitor = ScriptedPathMonitor(path)
        backgroundTasks = RecordingBackgroundTasks(log: effects)
        continued = FakeContinuedProcessing(log: effects)
    }

    /// Set before `launch`: how many chapters the library replaces and prepares at once.
    var chapterSlots: (replacements: Int, preparations: Int?)?

    var environment: NovelHereServices.Environment {
        let renderer = renderer
        let oneOff = oneOff
        var environment = NovelHereServices.Environment(
            applicationSupport: directory, secrets: secrets, pathMonitor: monitor, makeRenderer: { _ in renderer },
            localVoices: voices, session: session, nowPlaying: nowPlaying, remoteCommands: RecordingRemoteCommands(),
            backgroundTasks: backgroundTasks, clock: clock, dates: dates, cloud: cloud,
            makeOneOffClient: { secrets in oneOff.bound(to: secrets) }, continuedProcessing: continued,
            freeSpace: freeSpace, notifier: notifier, stopFlag: stopFlag)
        environment.chapterSlots = chapterSlots
        return environment
    }

    /// Launches the facade. With `consenting` (what the tests written before the consent gate
    /// assume) the cloud consent is given at once; a relaunch finds it stored either way.
    func launch(consenting: Bool = true) async throws {
        services = try await NovelHereServices.launch(environment)
        if consenting { try await services.giveCloudConsent() }
        await settle()
    }

    /// The next process: the same Application Support, secret store and wall clock (moved
    /// on a minute); a new listening clock, network, renderer and adapters.
    func relaunched(path: NetworkPathReport? = .wifi) -> ServicesRig {
        dates.advance(by: 60)
        return ServicesRig(directory: directory, secrets: secrets, dates: dates, path: path)
    }

    func removeFiles() {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Content

    /// Stores the test config (`Fixtures/azure-config.json`) as the import of earlier builds
    /// stored a file (decision 87: such rows stay as they are): the file's JSON with the
    /// key header's value replaced by `{{NOVELHERE_SECRET}}`, no `requestSize` (the file's
    /// `maxWordCount` 300 applies), its key in the secret store first, then the row; then
    /// the configs pushed. Another `id` (a second config: with `key`, the same key or
    /// another) and another `voice` change only those in the file. Returns `[id]`.
    @discardableResult
    func importConfig(
        id: String = TestContent.configID, voice: String = TestContent.configVoice,
        key: String = TestContent.placeholderKey
    ) async throws -> [String] {
        let text = try String(contentsOf: TestContent.configFile, encoding: .utf8)
            .replacingOccurrences(of: TestContent.configID, with: id)
            .replacingOccurrences(of: TestContent.configVoice, with: voice)
            .replacingOccurrences(of: TestContent.placeholderKey, with: "{{NOVELHERE_SECRET}}")
        let json = try JSONValue.parse(Data(text.utf8))
        let item = ConfigSecrets(primary: key)
        secrets.store(item, for: SecretReference(configID: id))
        try await database.cloudConfigs.insert(
            StoredCloudConfig(
                id: id, name: json["_TTSName"]?.stringValue ?? "", storedJSON: json, keyFingerprint: item.keyFingerprint),
            knownSecrets: item)
        await services.pushConfigs()
        await settle()
        return [id]
    }

    /// Writes `text` as a TXT file and imports it.
    func importBook(_ text: String = TestContent.book) async throws -> BookRecord {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("nh-book-\(UUID().uuidString).txt")
        try Data(text.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let book = try await services.importBook(from: file).book
        await settle()
        return book
    }

    // MARK: - Downloads

    /// Writes a download of `book` the way `startDownload` does (rows first, the starting
    /// voice frozen: the first config's voice at `speed`) and queues it: from `start` to
    /// `end` (default: the whole book), its total the characters of that text.
    @discardableResult
    func startDownload(
        _ book: BookRecord, speed: Double = 1, start: TextPosition = TextPosition(chapterIndex: 0, utf16Offset: 0),
        end: TextPosition? = nil, requestedSeconds: TimeInterval? = nil, allowsCellular: Bool = true,
        configIndex: Int = 0
    ) async throws -> DownloadID {
        let configs = try await database.cloudConfigs.all()
        let config = configs[configIndex]
        let azure = try #require(StoredConfigShape(config).azure).atSpeed(speed)
        let chapters = try database.books.chapters(bookID: book.id)
        let last = try #require(chapters.last)
        let end = end ?? TextPosition(chapterIndex: last.index, utf16Offset: last.utf16Length)
        let total = chapters.reduce(0) { sum, chapter in
            let from = chapter.index == start.chapterIndex ? start.utf16Offset : 0
            let to = chapter.index == end.chapterIndex ? end.utf16Offset : chapter.utf16Length
            guard chapter.index >= start.chapterIndex, chapter.index <= end.chapterIndex else { return sum }
            return sum + max(to - from, 0)
        }
        let row = StoredDownload(
            bookID: book.id, requestedSeconds: requestedSeconds, speed: speed, allowsCellular: allowsCellular,
            speaksChapterTitles: true, skipsFrontMatter: true, start: start, startTextHash: nil, end: end,
            totalCharacters: total, countedRatio: 2)
        let voice = StoredDownloadVoice(
            configID: config.id, displayName: config.name, synthesis: azure, from: start, reason: .start)
        let stored = try await database.downloads.create(download: row, startingVoice: voice)
        await services.downloadRunner.added(stored.id, bookID: book.id)
        await settle()
        return stored.id
    }

    /// A download's row now.
    func download(_ id: DownloadID) async throws -> StoredDownload? {
        try await database.downloads.download(id: id)
    }

    /// The stored pieces a download holds now.
    func heldPieces(_ id: DownloadID) async throws -> [PieceSummary] {
        guard let row = try await download(id) else { return [] }
        return try pieceRows(bookID: row.bookID).filter { $0.state == .complete && row.hold.holds($0.retentionPiece) }
    }

    /// Steps until the download is finished (or `limit` seconds pass).
    @discardableResult
    func runUntilFinished(_ id: DownloadID, limit: TimeInterval = 600) async -> Bool {
        await run(until: { (try? await self.download(id))??.state == .finished }, limit: limit, step: 0.5)
    }

    // MARK: - Time

    /// `seconds` of listening in steps of `step`: each renders that much audio (at 1x),
    /// moves both clocks, answers what is due and lets everything settle.
    func run(for seconds: TimeInterval, step: TimeInterval = 0.25) async {
        var left = seconds
        while left > 1e-9 {
            let length = min(step, left)
            await self.step(length)
            left -= length
        }
    }

    func step(_ seconds: TimeInterval) async {
        // The on-device renders the coordinator has under way (the sentence a Play started
        // rendering) are done and queued before any audio is rendered: in the rig they take
        // no listening time. Otherwise such an item can reach the renderer after
        // `waitForPulls` looked and before `renderOffline`, which renders the whole step in
        // one call on the renderer's actor, so the item's pull task cannot deliver its first
        // chunk in between, and a step as long as `RendererLimits.stallGraceSeconds` reports
        // a stall (shown as waiting for network) that a device, whose pull runs while the
        // output plays, does not have. Only the coordinator's own work is waited for: a
        // hand-off that a scheduler event still unread starts (the answer to a Play's forced
        // check, which the rig's network gives in real time) could still queue in that gap.
        // It has not been seen to; if it ever is, render each step in slices shorter than
        // the grace, each after `waitForPulls`.
        await services.coordinator.settle()
        await waitForPulls()
        let frames = CanonicalAudio.sampleCount(forSeconds: seconds)
        if outputIsLost {
            // Nothing renders, and nothing says so.
        } else if let listener {
            let part = CanonicalAudio.sampleCount(forSeconds: 0.05)
            for start in stride(from: 0, to: frames, by: part) {
                let rendered = await renderer.renderOffline(frameCount: min(part, frames - start))
                await listener(rendered, await renderer.position())
            }
        } else {
            _ = await renderer.renderOffline(frameCount: frames)
        }
        clock.advance(by: seconds)
        dates.advance(by: seconds)
        if watchesOutput { await renderer.runTimedPass() }
        await answerDue()
        await services.scheduler.runDueWork()
        await services.coordinator.runDueWork()
        await settle()
        notePath()
        states.append(services.coordinator.snapshot.state)
        highlights.append(services.coordinator.snapshot.sentence.map {
            SentencePosition(chapterIndex: $0.chapterIndex, sentenceIndex: $0.sentenceIndex)
        } ?? services.coordinator.playheadForTests)
    }

    /// Steps until `condition` holds, at most `limit` seconds. True when it held.
    @discardableResult
    func run(until condition: () async -> Bool, limit: TimeInterval, step: TimeInterval = 0.25) async -> Bool {
        var elapsed: TimeInterval = 0
        while elapsed < limit {
            if await condition() { return true }
            await self.step(step)
            elapsed += step
        }
        return await condition()
    }

    /// A key's limiter keeps 1 s between two grants (PLAN 6.5), and a one-off call waits for
    /// its slot on the listening clock (`SynthesisScheduler.oneOffSlot`), which moves only
    /// when the test moves it: moves both clocks past the spacing before the next call.
    func spaceOneOffCall() {
        clock.advance(by: 1.1)
        dates.advance(by: 1.1)
    }

    func answerDue() async {
        notePath()
        if cloud.deliverDue() { await settle() }
    }

    /// The path when each request and check went out. Read after every step and before
    /// every report: the path changes only through `report`.
    private func notePath() {
        let path = monitor.current?.path ?? .unknown
        for index in cloud.requests.indices where pathAtRequest[index] == nil {
            pathAtRequest[index] = path
        }
        for index in cloud.checks.indices where pathAtCheck[index] == nil {
            pathAtCheck[index] = path
        }
    }

    func report(_ report: NetworkPathReport) async {
        notePath()
        monitor.report(report)
        await settle()
    }

    /// Lets every task that has work run until all is quiet: the scheduler's passes and
    /// provider events, the coordinator's gate and its on-device renders, the readers of
    /// the event streams in between.
    func settle() async {
        guard let services else { return }
        for _ in 0..<4 {
            for _ in 0..<40 { await Task.yield() }
            await services.scheduler.idle()
            await services.coordinator.settle()
            await services.downloadRunner.idle()
        }
    }

    /// Waits until the renderer's pull tasks have decoded what they can.
    private func waitForPulls() async {
        for _ in 0..<2_000 {
            if await pullsAreDone() { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    /// Every pull task has decoded what it can: its source is done, it waits for room in
    /// the decode window, or it waits for bytes of a piece still arriving. The last is
    /// known when every reader of the piece's file waits: each pulling item playing it and
    /// the piece's analysis (decision 85: a piece plays while it arrives; without this a
    /// step waited out the 2 s limit whenever the audio caught up with the arrival edge).
    private func pullsAreDone() async -> Bool {
        let pulling = await renderer.snapshot().items.filter { !$0.sourceIsDone && !$0.isWaitingForRoom }
        guard !pulling.isEmpty else { return true }
        let queue = services.coordinator.queue
        var readers: [UUID: Int] = [:]
        for item in pulling {
            guard let piece = queue.first(where: { $0.id == item.id })?.cloudRun?.pieceID else { return false }
            readers[piece, default: 0] += 1
        }
        for (piece, count) in readers {
            guard let file = (try? await services.audioStore.bytes(for: piece)) as? PieceFile, file.isArriving,
                  file.waitingReads >= count + 1
            else { return false }
        }
        return true
    }

    // MARK: - Reading

    var snapshot: NowPlayingSnapshot { services.coordinator.snapshot }

    var database: StorageDatabase { services.database }

    /// What the stored listening position says now, after the writer is done.
    func storedPosition(bookID: String) async throws -> SavedPosition? {
        await services.coordinator.positionWriter.flushed()
        return try await database.positions.position(bookID: bookID, kind: .listening)
    }

    /// The playhead as a sentence of its chapter.
    func chapter(_ index: Int, of bookID: String) async throws -> PreparedChapter {
        try await services.library.chapter(bookID: bookID, index: index)
    }

    /// Every piece file under `Audio/` and every partial one.
    func audioFiles() -> (complete: [String], partial: [String]) {
        let root = directory.appendingPathComponent("Audio")
        let files = (FileManager.default.enumerator(atPath: root.path)?.allObjects as? [String]) ?? []
        return (files.filter { $0.hasSuffix(".mp3") }.sorted(), files.filter { $0.hasSuffix(".partial") }.sorted())
    }

    /// The rows of the audio-piece index.
    func pieceRows(bookID: String? = nil) throws -> [PieceSummary] {
        try database.audioPieces.summaries(bookID: bookID)
    }

    /// The store agrees with itself: every complete row has its file and every piece file
    /// a complete row, no partial file is left, and no two complete pieces of a chapter
    /// overlap (no text bought twice). Returns what is wrong.
    func storeProblems() throws -> [String] {
        let rows = try pieceRows()
        let complete = rows.filter { $0.state == .complete }
        let files = audioFiles()
        var problems: [String] = []
        if Set(files.complete) != Set(complete.map(\.fileName)) {
            problems.append("files \(files.complete.count) vs complete rows \(complete.count)")
        }
        if !files.partial.isEmpty { problems.append("partial files \(files.partial)") }
        for (_, pieces) in Dictionary(grouping: complete, by: { "\($0.bookID)/\($0.chapterIndex)/\($0.fingerprint)" }) {
            let ranges = pieces.map(\.utf16Range).sorted { $0.lowerBound < $1.lowerBound }
            for (earlier, later) in zip(ranges, ranges.dropFirst()) where earlier.upperBound > later.lowerBound {
                problems.append("overlap \(earlier) \(later)")
            }
        }
        return problems
    }

    /// The most request starts in any rolling 60 s (PLAN 6.5: at most 18 per key).
    var mostStartsInAnyMinute: Int {
        let times = cloud.requests.map(\.at)
        return times.indices.map { first in times[first...].prefix { $0 - times[first] < 60 }.count }.max() ?? 0
    }

    /// Requests and checks sent while the path said there was none (PLAN 6.7 rule 1:
    /// nothing is sent, no text, no checks).
    var sentWithoutPath: [String] {
        pathAtRequest.filter { $0.value == NetworkPath.none }.map { "request \($0.key)" }
            + pathAtCheck.filter { $0.value == NetworkPath.none }.map { "check \($0.key)" }
    }
}

extension PlaybackCoordinator {
    /// The playhead, for a step before anything was highlighted.
    var playheadForTests: SentencePosition { playhead }
}
