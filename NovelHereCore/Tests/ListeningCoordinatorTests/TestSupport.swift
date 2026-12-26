import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import ListeningTestSupport
import Synchronization
import TTSControl
import TTSPlanning
@testable import ListeningCoordinator

// Fakes for the coordinator's dependencies. Each records what it was asked, in order; the
// calls of the renderer, the session, Now Playing and the background tasks also go to one
// shared log, so a test can check the order across them.

extension LifecycleMachine.Phase {
    var isPausedCold: Bool {
        if case .pausedCold = self { return true }
        return false
    }
}

final class CallLog: Sendable {
    private let entries = Mutex<[String]>([])

    func append(_ entry: String) {
        entries.withLock { $0.append(entry) }
    }

    var all: [String] { entries.withLock { $0 } }

    func clear() {
        entries.withLock { $0 = [] }
    }
}

/// The renderer as a script: it records every call and keeps what was enqueued; the test
/// sets the position and sends the events.
final class ScriptedRenderer: AudioRenderer {
    enum Call: Equatable {
        case prepare, discardPausedGraph, rebuild, play, pause, stop
        case enqueue(RenderItemID)
        case truncate(RenderItemID, Int)
        case setOutputGain(Float, TimeInterval)
        case setBoost(Double?)
    }

    private struct State {
        var calls: [Call] = []
        var items: [RenderItem] = []
        var position: RenderPosition?
        var isEngineRunning = false
        var playError: RendererError?
        var runsAfterPlay = true
    }

    private let state = Mutex(State())
    private let broadcaster = StreamBroadcaster<RendererEvent>()
    /// `prepare` waits while held (a graph that takes its time to build).
    private let preparing = Mutex((holds: false, held: [CheckedContinuation<Void, Never>]()))
    let log: CallLog

    init(log: CallLog) {
        self.log = log
    }

    func events() async -> AsyncStream<RendererEvent> { broadcaster.subscribe() }

    func prepare() async throws {
        if preparing.withLock({ $0.holds }) {
            await withCheckedContinuation { continuation in preparing.withLock { $0.held.append(continuation) } }
        }
        record(.prepare)
    }

    func holdPrepare() { preparing.withLock { $0.holds = true } }

    func releasePrepare() {
        let held = preparing.withLock { state in
            defer { state = (false, []) }
            return state.held
        }
        for continuation in held { continuation.resume() }
    }

    var heldPrepares: Int { preparing.withLock { $0.held.count } }

    func discardPausedGraph() async { record(.discardPausedGraph) }
    func rebuild() async { record(.rebuild) }

    func enqueue(_ item: RenderItem) async {
        record(.enqueue(item.id))
        state.withLock { $0.items.append(item) }
    }

    func truncate(_ item: RenderItemID, atSample sample: Int) async { record(.truncate(item, sample)) }

    func play() async throws {
        record(.play)
        let failure = state.withLock { state -> RendererError? in
            if let error = state.playError { return error }
            state.isEngineRunning = state.runsAfterPlay
            return nil
        }
        if let failure { throw failure }
    }

    func pause() async {
        record(.pause)
        state.withLock { $0.isEngineRunning = false }
    }

    func stop() async {
        record(.stop)
        state.withLock { $0.position = nil }
    }

    func setOutputGain(_ gain: Float, rampSeconds: TimeInterval) async { record(.setOutputGain(gain, rampSeconds)) }
    func setBoost(_ decibels: Double?) async { record(.setBoost(decibels)) }

    func position() async -> RenderPosition? { state.withLock { $0.position } }

    var isEngineRunning: Bool {
        get async { state.withLock { $0.isEngineRunning } }
    }

    // MARK: Script

    var calls: [Call] { state.withLock { $0.calls } }
    var items: [RenderItem] { state.withLock { $0.items } }

    func item(_ id: RenderItemID) -> RenderItem? { items.first { $0.id == id } }

    func setPosition(_ position: RenderPosition?) { state.withLock { $0.position = position } }

    func failPlay(with error: RendererError?) { state.withLock { $0.playError = error } }

    /// `play` returns without the engine running (the contract's check).
    func setRunsAfterPlay(_ runs: Bool) { state.withLock { $0.runsAfterPlay = runs } }

    func emit(_ event: RendererEvent) { broadcaster.yield(event) }

    func clearCalls() { state.withLock { $0.calls = [] } }

    private func record(_ call: Call) {
        state.withLock { $0.calls.append(call) }
        log.append("renderer.\(Self.name(of: call))")
    }

    private static func name(of call: Call) -> String {
        switch call {
        case .prepare: "prepare"
        case .discardPausedGraph: "discardPausedGraph"
        case .rebuild: "rebuild"
        case .play: "play"
        case .pause: "pause"
        case .stop: "stop"
        case .enqueue: "enqueue"
        case .truncate: "truncate"
        case .setOutputGain: "setOutputGain"
        case .setBoost: "setBoost"
        }
    }
}

/// The scheduler as the test drives it: demands and triggers recorded, `chapterAudio(for:)`
/// answered from what the test set, events sent by the test.
final class FakeScheduler: SynthesisScheduling {
    private struct State {
        var demands: [ListeningDemand] = []
        var triggers: [SchedulerTrigger] = []
        var audio: [ChapterKey: ChapterAudio] = [:]
    }

    private let state = Mutex(State())
    private let broadcaster = StreamBroadcaster<SchedulerEvent>()

    func update(_ demand: ListeningDemand) async { state.withLock { $0.demands.append(demand) } }
    func trigger(_ trigger: SchedulerTrigger) async { state.withLock { $0.triggers.append(trigger) } }
    func events() async -> AsyncStream<SchedulerEvent> { broadcaster.subscribe() }
    func chapterAudio(for chapter: ChapterKey) async -> ChapterAudio? { state.withLock { $0.audio[chapter] } }
    func forgetBook(_ bookID: String) async {}

    var demands: [ListeningDemand] { state.withLock { $0.demands } }
    var triggers: [SchedulerTrigger] { state.withLock { $0.triggers } }
    var lastDemand: ListeningDemand? { demands.last }

    func setAudio(_ audio: ChapterAudio) { state.withLock { $0.audio[audio.chapter] = audio } }

    func emit(_ event: SchedulerEvent) { broadcaster.yield(event) }

    func clear() { state.withLock { $0.demands = []; $0.triggers = [] } }
}

struct DataBytes: PieceByteSource {
    let data: Data

    func read(at offset: Int, maxLength: Int) async throws -> Data {
        guard offset < data.count else { return Data() }
        return data.subdata(in: offset..<min(data.count, offset + maxLength))
    }

}

final class FakePieces: PieceAudioSource {
    private struct State {
        var records: [UUID: PieceRecord] = [:]
        var bytes: [UUID: Data] = [:]
        var removed: Set<UUID> = []
        var played: [[UUID]] = []
    }

    private let state = Mutex(State())

    func bytes(for pieceID: UUID) async throws(PieceReadError) -> any PieceByteSource {
        let (removed, data) = state.withLock { ($0.removed.contains(pieceID), $0.bytes[pieceID]) }
        if removed { throw .removed }
        return DataBytes(data: data ?? Data())
    }

    func record(of pieceID: UUID) async -> PieceRecord? { state.withLock { $0.records[pieceID] } }

    func markPlayed(_ pieceIDs: [UUID]) async { state.withLock { $0.played.append(pieceIDs) } }

    func add(_ record: PieceRecord, bytes: Data = Data()) {
        state.withLock {
            $0.records[record.id] = record
            $0.bytes[record.id] = bytes
        }
    }

    func remove(_ pieceID: UUID) { state.withLock { _ = $0.removed.insert(pieceID) } }

    var played: [[UUID]] { state.withLock { $0.played } }
}

/// Positions in memory, both kinds with their dates (a clock of its own: each write a second
/// after the last). Like the GRDB store, a read refuses to run in a canceled task; a read may
/// also be scripted to fail, a clear to fail, and `positions(bookID:)` to wait until released.
final class MemoryPositions: ListeningPositionStore {
    struct ReadFailed: Error {}
    struct ClearFailed: Error {}

    private struct State {
        var positions: [String: StoredListeningPosition] = [:]
        var listeningDates: [String: Date] = [:]
        var reading: [String: DatedPosition] = [:]
        var saves: [StoredListeningPosition] = []
        var clears: [(bookID: String, reading: StopReading?)] = []
        /// The active listening progress's book as written (decision 91), and every write.
        var active: String?
        var activeWrites: [String?] = []
        var failsReads = false
        var failsClears = false
        var holdsPositions = false
        var held: [CheckedContinuation<Void, Never>] = []
        var clock = Date(timeIntervalSince1970: 2_000_000)
    }

    private let state = Mutex(State())

    /// The next write's date.
    private static func tick(_ state: inout State) -> Date {
        state.clock = state.clock.addingTimeInterval(1)
        return state.clock
    }

    func save(_ position: StoredListeningPosition, bookID: String) async throws {
        state.withLock {
            $0.positions[bookID] = position
            $0.listeningDates[bookID] = Self.tick(&$0)
            $0.saves.append(position)
        }
    }

    func position(bookID: String) async throws -> StoredListeningPosition? {
        try Task.checkCancellation()
        if state.withLock({ $0.failsReads }) { throw ReadFailed() }
        return state.withLock { $0.positions[bookID] }
    }

    func positions(bookID: String) async throws -> StoredBookPositions {
        if state.withLock({ $0.holdsPositions }) {
            await withCheckedContinuation { continuation in state.withLock { $0.held.append(continuation) } }
        }
        try Task.checkCancellation()
        if state.withLock({ $0.failsReads }) { throw ReadFailed() }
        return state.withLock { state in
            StoredBookPositions(
                reading: state.reading[bookID],
                listening: state.positions[bookID].map {
                    DatedPosition(stored: $0, savedAt: state.listeningDates[bookID] ?? state.clock)
                })
        }
    }

    func clear(bookID: String, reading: StopReading?) async throws {
        try state.withLock { state in
            state.clears.append((bookID, reading))
            if state.failsClears { throw ClearFailed() }
            state.positions[bookID] = nil
            state.listeningDates[bookID] = nil
            guard let reading else { return }
            if let row = state.reading[bookID] {
                guard let since = reading.ifUnchangedSince, row.savedAt <= since else { return }
            }
            let stored = StoredListeningPosition(position: reading.position, chapterTextHash: "reading")
            state.reading[bookID] = DatedPosition(stored: stored, savedAt: Self.tick(&state))
        }
    }

    func setActive(bookID: String?) async throws {
        state.withLock {
            $0.active = bookID
            $0.activeWrites.append(bookID)
        }
    }

    var saves: [StoredListeningPosition] { state.withLock { $0.saves } }
    var active: String? { state.withLock { $0.active } }
    var activeWrites: [String?] { state.withLock { $0.activeWrites } }
    var clears: [(bookID: String, reading: StopReading?)] { state.withLock { $0.clears } }
    var listening: [String: StoredListeningPosition] { state.withLock { $0.positions } }

    func readingPosition(bookID: String) -> DatedPosition? { state.withLock { $0.reading[bookID] } }

    /// The listening position, saved now.
    func set(_ position: StoredListeningPosition, bookID: String) {
        state.withLock {
            $0.positions[bookID] = position
            $0.listeningDates[bookID] = Self.tick(&$0)
        }
    }

    /// The reading position, saved now (after every write before it).
    func setReading(_ position: TextPosition, hash: String = "reading", bookID: String) {
        state.withLock {
            $0.reading[bookID] = DatedPosition(
                stored: StoredListeningPosition(position: position, chapterTextHash: hash), savedAt: Self.tick(&$0))
        }
    }

    func failReads(_ fails: Bool) { state.withLock { $0.failsReads = fails } }
    func failClears(_ fails: Bool) { state.withLock { $0.failsClears = fails } }

    /// `positions(bookID:)` waits until `releasePositions`.
    func holdPositions() { state.withLock { $0.holdsPositions = true } }

    func releasePositions() {
        let held = state.withLock { state in
            defer {
                state.holdsPositions = false
                state.held = []
            }
            return state.held
        }
        for continuation in held { continuation.resume() }
    }

    var heldPositionReads: Int { state.withLock { $0.held.count } }
}

final class RecordingSession: AudioSessionControlling {
    private let failure = Mutex<AudioSessionError?>(nil)
    private let counts = Mutex((activations: 0, deactivations: 0))
    private let holding = Mutex((holds: false, held: [CheckedContinuation<Void, Never>]()))
    let log: CallLog

    init(log: CallLog) {
        self.log = log
    }

    func activate(mixesWithOthers: Bool, diagnostics: any DiagnosticsSink) async throws(AudioSessionError) {
        log.append(mixesWithOthers ? "session.activate(mixing)" : "session.activate")
        counts.withLock { $0.activations += 1 }
        if let error = refusals.withLock({ $0[mixesWithOthers] }) { throw error }
        if holding.withLock({ $0.holds }) {
            await withCheckedContinuation { continuation in holding.withLock { $0.held.append(continuation) } }
        }
        if let error = failure.withLock({ $0 }) { throw error }
    }

    /// `activate` waits until `release` (a session that takes its time).
    func hold() { holding.withLock { $0.holds = true } }

    func release() {
        let held = holding.withLock { state in
            defer { state = (false, []) }
            return state.held
        }
        for continuation in held { continuation.resume() }
    }

    var heldCount: Int { holding.withLock { $0.held.count } }

    func restoreExclusiveConfiguration(diagnostics: any DiagnosticsSink) async { log.append("session.restoreExclusive") }

    func deactivate(diagnostics: any DiagnosticsSink) async {
        log.append("session.deactivate")
        counts.withLock { $0.deactivations += 1 }
    }

    func fail(with error: AudioSessionError?) { failure.withLock { $0 = error } }

    /// Refuses only a session that mixes, or only one that does not, until told otherwise.
    func refuse(mixing: Bool, with error: AudioSessionError?) { refusals.withLock { $0[mixing] = error } }
    private let refusals = Mutex<[Bool: AudioSessionError]>([:])

    private let others = Mutex(OtherAudio.none)

    private let reads = Mutex(0)
    var otherAudioReads: Int { reads.withLock { $0 } }

    private let deferred = Mutex(false)
    func setSpeechDeferred(_ value: Bool) { deferred.withLock { $0 = value } }
    func shouldDeferSpeech() async -> Bool { deferred.withLock { $0 } }
    func otherAudio() async -> OtherAudio {
        reads.withLock { $0 += 1 }
        return others.withLock { $0 }
    }

    /// What the other apps play from now on (nothing until set).
    func setOtherAudio(_ other: OtherAudio) { others.withLock { $0 = other } }

    /// Each activation so far: whether it mixed.
    var modes: [Bool] {
        log.all.compactMap { ["session.activate": false, "session.activate(mixing)": true][$0] }
    }

    private let current = Mutex(AudioRoute(ports: [.speaker]))

    func route() async -> AudioRoute { current.withLock { $0 } }

    /// Where the audio goes from now on (the phone's speaker until set).
    func setRoute(_ route: AudioRoute) { current.withLock { $0 = route } }

    var activations: Int { counts.withLock { $0.activations } }
    var deactivations: Int { counts.withLock { $0.deactivations } }
}

final class RecordingNowPlaying: NowPlayingPublishing {
    private let published = Mutex<[NowPlayingInfo]>([])
    private let clears = Mutex(0)
    let log: CallLog

    init(log: CallLog) {
        self.log = log
    }

    func publish(_ info: NowPlayingInfo) async {
        log.append("nowPlaying.publish")
        published.withLock { $0.append(info) }
    }

    func clear() async {
        log.append("nowPlaying.clear")
        clears.withLock { $0 += 1 }
    }

    var infos: [NowPlayingInfo] { published.withLock { $0 } }
    var clearCount: Int { clears.withLock { $0 } }
}

final class RecordingRemoteCommands: RemoteCommandConfiguring {
    private let configurations = Mutex<[RemoteCommandConfiguration]>([])

    func configure(_ configuration: RemoteCommandConfiguration) async { configurations.withLock { $0.append(configuration) } }

    var all: [RemoteCommandConfiguration] { configurations.withLock { $0 } }
}

final class RecordingBackgroundTasks: BackgroundTaskRunning {
    private struct State {
        var next = 1
        var begun: [BackgroundTaskID] = []
        var ended: [BackgroundTaskID] = []
        var expirations: [Int: @Sendable () -> Void] = [:]
    }

    private let state = Mutex(State())
    let log: CallLog

    init(log: CallLog) {
        self.log = log
    }

    func begin(onExpiration: @escaping @Sendable () -> Void) async -> BackgroundTaskID? {
        log.append("task.begin")
        return state.withLock { state in
            let id = BackgroundTaskID(rawValue: state.next)
            state.next += 1
            state.begun.append(id)
            state.expirations[id.rawValue] = onExpiration
            return id
        }
    }

    func end(_ task: BackgroundTaskID) async {
        log.append("task.end")
        state.withLock { $0.ended.append(task) }
    }

    var begun: [BackgroundTaskID] { state.withLock { $0.begun } }
    var ended: [BackgroundTaskID] { state.withLock { $0.ended } }
    var held: Set<BackgroundTaskID> { state.withLock { Set($0.begun).subtracting($0.ended) } }

    /// The system's expiration handler for the task begun last.
    func expireLast() {
        let handler = state.withLock { state in state.begun.last.flatMap { state.expirations[$0.rawValue] } }
        handler?()
    }
}

/// On-device voices as the test lists them. A render gives `samplesPerCharacter` samples per
/// character at `amplitude`, divided by the speed it is rendered at (the voice speaks at the
/// speed, design-2 §1.9); a voice may be scripted to fail; renders may be held until the
/// test lets them go.
final class FakeLocalVoices: LocalVoiceProvider {
    private struct State {
        var voices: [LocalVoice] = []
        var failures: [String: LocalVoiceError] = [:]
        var textFailures: [String: LocalVoiceError] = [:]
        var renders: [(text: String, voiceID: String)] = []
        var rates: [Double] = []
        var maximumRate = 2.0
        var isHolding = false
        var ignoresCancellation = false
        var held: [CheckedContinuation<Void, Never>] = []
        var listings = 0
    }

    static let samplesPerCharacter = 2_400
    private let state = Mutex(State())
    let amplitude: Float

    init(amplitude: Float = 0.1) {
        self.amplitude = amplitude
    }

    func installedVoices() async -> [LocalVoice] {
        state.withLock {
            $0.listings += 1
            return $0.voices
        }
    }

    func render(_ text: String, voiceID: String) async throws -> PCMChunk {
        try await render(text, voiceID: voiceID, rate: 1)
    }

    var maximumRate: Double { state.withLock { $0.maximumRate } }

    func render(_ text: String, voiceID: String, rate: Double) async throws -> PCMChunk {
        let (failure, holds, ignoresCancellation) = state.withLock { state -> (LocalVoiceError?, Bool, Bool) in
            state.renders.append((text, voiceID))
            state.rates.append(rate)
            return (state.failures[voiceID] ?? state.textFailures[text], state.isHolding, state.ignoresCancellation)
        }
        if holds {
            await withCheckedContinuation { continuation in state.withLock { $0.held.append(continuation) } }
        }
        if !ignoresCancellation { try Task.checkCancellation() }
        if let failure { throw failure }
        if text.isEmpty { throw LocalVoiceError.nothingToSay }
        let count = Int((Double(text.count * Self.samplesPerCharacter) / max(min(rate, maximumRate), 0.5)).rounded())
        return PCMChunk(samples: [Float](repeating: amplitude, count: count))
    }

    func setVoices(_ voices: [LocalVoice]) { state.withLock { $0.voices = voices } }
    func fail(_ voiceID: String, with error: LocalVoiceError?) { state.withLock { $0.failures[voiceID] = error } }
    func fail(text: String, with error: LocalVoiceError?) { state.withLock { $0.textFailures[text] = error } }
    func hold(_ holds: Bool) { state.withLock { $0.isHolding = holds } }
    /// A voice that finishes the sentence although it was asked to stop.
    func ignoreCancellation() { state.withLock { $0.ignoresCancellation = true } }

    func release() {
        let held = state.withLock { state in
            defer { state.held = [] }
            return state.held
        }
        for continuation in held { continuation.resume() }
    }

    var renders: [(text: String, voiceID: String)] { state.withLock { $0.renders } }
    /// How many times the installed voices were listed.
    var listings: Int { state.withLock { $0.listings } }
    /// The speed of every render, in order.
    var rates: [Double] { state.withLock { $0.rates } }
    func setMaximumRate(_ rate: Double) { state.withLock { $0.maximumRate = rate } }
    var heldCount: Int { state.withLock { $0.held.count } }
}

/// `InMemoryBookText` with chapters that can be made unreadable (a text file gone missing).
final class BreakableBookText: BookTextSource {
    let inner: InMemoryBookText
    private let broken = Mutex<[Int: BookTextError]>([:])

    init(_ inner: InMemoryBookText) {
        self.inner = inner
    }

    func outline(bookID: String) async throws(BookTextError) -> BookOutline { try await inner.outline(bookID: bookID) }

    func chapter(bookID: String, index: Int) async throws(BookTextError) -> PreparedChapter {
        if let error = broken.withLock({ $0[index] }) { throw error }
        return try await inner.chapter(bookID: bookID, index: index)
    }

    func changes() async -> AsyncStream<BookTextChange> { await inner.changes() }

    /// Chapter `index` fails with `error` from now on (the text file gone missing, or the
    /// catalog unreadable).
    func breakChapter(_ index: Int, with error: BookTextError = .textUnavailable) {
        broken.withLock { $0[index] = error }
    }

    /// Chapter `index` can be read again.
    func repairChapter(_ index: Int) {
        broken.withLock { $0[index] = nil }
    }
}

// MARK: - Book and audio fixtures

enum Fixture {
    static let bookID = "book"
    static let voice = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-TestNeural", outputFormat: "mp3-24k")
    static let configID = "config-1"
    static let created = Date(timeIntervalSince1970: 1_000_000)

    static let localVoice = LocalVoice(id: "voice.zh.compact", name: "Tingting", language: "zh-CN", quality: .compact)
    static let betterVoice = LocalVoice(id: "voice.zh.premium", name: "Yu-shu", language: "zh-CN", quality: .premium)

    /// A sentence of display text, written for the tests: long enough that the splitter
    /// keeps it on its own.
    static func sentence(_ chapter: Int, _ index: Int) -> String {
        "第\(chapter)章的第\(index)句，写一点文字。"
    }

    /// A chapter: an optional title line in a heading run, then paragraphs of sentences.
    static func chapter(_ number: Int, title: Bool = false, paragraphs: [Int], frontMatter: Bool = false) -> ChapterContent {
        var lines: [String] = []
        var runs: [ChapterContent.StyleRun] = []
        let heading = "第\(number)章"
        if title {
            lines.append(heading)
            runs.append(ChapterContent.StyleRun(range: 0..<heading.utf16.count, kind: .heading(level: 1)))
        }
        var index = 0
        for count in paragraphs {
            lines.append((0..<count).map { offset in sentence(number, index + offset) }.joined())
            index += count
        }
        return ChapterContent(
            title: title ? heading : "Chapter \(number)", text: lines.joined(separator: "\n"), styleRuns: runs,
            isFrontMatter: frontMatter)
    }

    static func book(_ chapters: [ChapterContent], language: String? = "zh-CN") -> InMemoryBookText {
        let text = InMemoryBookText()
        text.add(bookID: bookID, metadata: BookMetadata(title: "测试之书", author: "作者", language: language), chapters: chapters)
        return text
    }

    /// A stored piece over `sentences` (spoken ones get entries): each entry `seconds` long,
    /// with offsets at the given confidences (1 = an entry point), then 0.64 s of padding.
    static func piece(
        _ chapter: PreparedChapter, sentences range: Range<Int>, seconds: TimeInterval = 2,
        confidences: [Double]? = nil, aligned: Bool = true, speechStart: TimeInterval = 0.13,
        fingerprint: VoiceFingerprint = voice
    ) -> PieceRecord {
        let spoken = range.filter { !chapter.sentences[$0].isSkipped }
        let entries = spoken.map {
            StoredPiece.SentenceEntry(utf16Range: chapter.sentences[$0].storedRange, hash: chapter.sentences[$0].hash!)
        }
        let offsets = spoken.indices.map { index in
            StoredPiece.SentenceOffset(time: speechStart + Double(index) * seconds, confidence: confidences?[index] ?? 1)
        }
        let duration = speechStart + Double(spoken.count) * seconds + 0.64
        let piece = StoredPiece(
            bookID: chapter.bookID, chapterIndex: chapter.index,
            // Stored ranges, as `PiecePlanner` records them (decision 121).
            utf16Range: chapter.sentences[range.lowerBound].storedRange.lowerBound..<chapter.sentences[range.upperBound - 1].storedRange.upperBound,
            sentences: entries, fingerprint: fingerprint, duration: duration, sentenceOffsets: aligned ? offsets : nil,
            byteCount: 1_000, createdAt: created)
        return PieceRecord(
            piece: piece, fileName: "\(piece.id).mp3", state: .complete, speechStart: speechStart,
            speechEnd: duration - 0.64, speechLevelDBFS: -20)
    }

    static func audio(
        _ chapter: PreparedChapter, stored: [PieceRecord] = [], arriving: [ArrivingPiece] = [],
        localOnly: [Range<Int>] = [], revision: UInt64 = 1, speakingTitle: Bool = true, fingerprint: VoiceFingerprint = voice,
        listsVoice: Bool = false, fallbacks: [SourcedCoverage] = []
    ) -> ChapterAudio {
        let sentences = chapter.sentences(speakingTitle: speakingTitle)
        let voices = stored.isEmpty && arriving.isEmpty && !listsVoice
            ? []
            : [VoiceCoverage(
                configID: configID, fingerprint: fingerprint,
                coverage: CoverageMap(
                    chapterIndex: chapter.index, fingerprint: fingerprint, sentences: sentences, pieces: stored.map(\.piece)))]
        return ChapterAudio(
            chapter: ChapterKey(bookID: chapter.bookID, chapterIndex: chapter.index), sentences: sentences, voices: voices,
            arriving: arriving, localOnly: localOnly, revision: revision, fallbacks: fallbacks)
    }

    // MARK: Downloads (Play First, FINAL v4)

    static let downloadID = DownloadID(rawValue: "download-1")
    /// Another voice at 1.2x: what a download made before the listener changed both.
    static let downloadVoice = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", outputFormat: "mp3-24k", serverRate: "1.20")
    static let downloadConfigID = "config-download"

    /// A download's coverage of `chapter` (`ChapterAudio.fallbacks`) over the pieces given.
    static func download(
        _ chapter: PreparedChapter, pieces: [PieceRecord], id: DownloadID = downloadID,
        fingerprint: VoiceFingerprint = downloadVoice, voiceName: String = "Xiaoxiao", speed: Double = 1.2,
        madeAt: Date = created, speakingTitle: Bool = true
    ) -> SourcedCoverage {
        SourcedCoverage(
            origin: .download(id), configID: downloadConfigID, fingerprint: fingerprint, voiceName: voiceName, speed: speed,
            madeAt: madeAt,
            coverage: CoverageMap(
                chapterIndex: chapter.index, fingerprint: fingerprint, sentences: chapter.sentences(speakingTitle: speakingTitle),
                pieces: pieces.map(\.piece)))
    }

    /// The link offline: no path.
    static let offline = LinkStatus(
        activeConfigID: configID, activeVoice: voice, state: .offline, outlook: .expected, path: .offline)


    static func arriving(
        _ chapter: PreparedChapter, sentences range: Range<Int>, offsets: [StoredPiece.SentenceOffset]? = nil, id: UUID = UUID(),
        fingerprint: VoiceFingerprint = voice, bytes: any PieceByteSource = DataBytes(data: Data())
    ) -> ArrivingPiece {
        ArrivingPiece(
            pieceID: id, configID: configID, fingerprint: fingerprint, sentenceRange: range,
            spokenSentences: range.filter { !chapter.sentences[$0].isSkipped }, bytes: bytes, provisionalOffsets: offsets)
    }

    /// The test voice at 1.5x: what the scheduler buys after a commit at 1.5.
    static let fastVoice = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-TestNeural", outputFormat: "mp3-24k", serverRate: "1.50")

    static let healthy = LinkStatus(activeConfigID: configID, activeVoice: voice, state: .healthy, outlook: .expected)
}

/// Everything a coordinator test needs, on the main actor with the coordinator.
@MainActor
final class Harness {
    let log = CallLog()
    let clock = ManualListeningClock(start: 100)
    let scheduler = FakeScheduler()
    let pieces = FakePieces()
    let positions: MemoryPositions
    let voices = FakeLocalVoices()
    let diagnostics = InMemoryDiagnostics()
    let remote = RecordingRemoteCommands()
    let renderer: ScriptedRenderer
    let session: RecordingSession
    let nowPlaying: RecordingNowPlaying
    let tasks: RecordingBackgroundTasks
    let text: InMemoryBookText
    let bookText: BreakableBookText
    private(set) var coordinator: PlaybackCoordinator!

    init(
        chapters: [ChapterContent] = [Fixture.chapter(0, paragraphs: [3, 3])], preferences: ListeningPreferences = ListeningPreferences(),
        positions: MemoryPositions = MemoryPositions(), language: String? = "zh-CN"
    ) {
        renderer = ScriptedRenderer(log: log)
        session = RecordingSession(log: log)
        nowPlaying = RecordingNowPlaying(log: log)
        tasks = RecordingBackgroundTasks(log: log)
        text = Fixture.book(chapters, language: language)
        bookText = BreakableBookText(text)
        self.positions = positions
        voices.setVoices([Fixture.localVoice])
        coordinator = PlaybackCoordinator(Self.dependencies(
            scheduler: scheduler, text: bookText, pieces: pieces, renderer: renderer, voices: voices, positions: positions,
            session: session, nowPlaying: nowPlaying, remote: remote, tasks: tasks, diagnostics: diagnostics, clock: clock),
            preferences: preferences)
    }

    /// Waits for the gate only: what a test does while an on-device render is held.
    func settleGate() async {
        await coordinator.settle(waitingForRenders: false)
    }

    /// Lets the main actor run until `condition` holds (or gives up after many turns).
    func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<10_000 where !condition() {
            await Task.yield()
        }
    }

    static func dependencies(
        scheduler: FakeScheduler, text: any BookTextSource, pieces: FakePieces, renderer: ScriptedRenderer, voices: FakeLocalVoices,
        positions: MemoryPositions, session: RecordingSession, nowPlaying: RecordingNowPlaying, remote: RecordingRemoteCommands,
        tasks: RecordingBackgroundTasks, diagnostics: InMemoryDiagnostics, clock: ManualListeningClock
    ) -> PlaybackCoordinator.Dependencies {
        PlaybackCoordinator.Dependencies(
            scheduler: scheduler, bookText: text, pieces: pieces, renderer: renderer, localVoices: voices, positions: positions,
            session: session, nowPlaying: nowPlaying, remoteCommands: remote, backgroundTasks: tasks, diagnostics: diagnostics,
            clock: clock)
    }

    /// A new coordinator over the same fakes and store: what a relaunch makes.
    func relaunch(preferences: ListeningPreferences = ListeningPreferences()) async {
        await coordinator.positionWriter.flushed()
        coordinator = PlaybackCoordinator(Self.dependencies(
            scheduler: scheduler, text: bookText, pieces: pieces, renderer: renderer, voices: voices, positions: positions,
            session: session, nowPlaying: nowPlaying, remote: remote, tasks: tasks, diagnostics: diagnostics, clock: clock),
            preferences: preferences)
        await start()
    }

    /// Starts the coordinator and, unless told otherwise, sends a healthy link: cloud audio
    /// is expected.
    func start(link: LinkStatus? = Fixture.healthy) async {
        await coordinator.start()
        if let link { await coordinator.handleSchedulerEvent(.link(link)) }
        await settle()
    }

    /// Stores pieces over `ranges` of chapter `index` and makes them what the scheduler
    /// serves (sent as an event with `publish`).
    @discardableResult
    func store(
        chapter index: Int, _ ranges: [Range<Int>], confidences: [[Double]?]? = nil, level: Double = -20,
        localOnly: [Range<Int>] = [], revision: UInt64 = 1, publish: Bool = false
    ) async -> [PieceRecord] {
        let chapter = await self.chapter(index)
        let records = ranges.enumerated().map { offset, range in
            var record = Fixture.piece(chapter, sentences: range, confidences: confidences?[offset])
            record.speechLevelDBFS = level
            return record
        }
        for record in records { pieces.add(record) }
        let audio = Fixture.audio(chapter, stored: records, localOnly: localOnly, revision: revision)
        if publish { await self.publish(audio) } else { setAudio(audio) }
        return records
    }

    func chapter(_ index: Int) async -> PreparedChapter {
        try! await text.chapter(bookID: Fixture.bookID, index: index)
    }

    /// Stores a download's pieces over `ranges` of chapter `index` (in the fake store, so
    /// they can be read) and returns them with the download's coverage.
    func storeDownload(
        chapter index: Int, _ ranges: [Range<Int>], fingerprint: VoiceFingerprint = Fixture.downloadVoice,
        id: DownloadID = Fixture.downloadID, voiceName: String = "Xiaoxiao", speed: Double = 1.2
    ) async -> (records: [PieceRecord], coverage: SourcedCoverage) {
        let chapter = await self.chapter(index)
        let records = ranges.map { Fixture.piece(chapter, sentences: $0, fingerprint: fingerprint) }
        for record in records { pieces.add(record) }
        return (records, Fixture.download(chapter, pieces: records, id: id, fingerprint: fingerprint, voiceName: voiceName, speed: speed))
    }

    /// Sets what `chapterAudio(for:)` answers and sends it as an event.
    func publish(_ audio: ChapterAudio) async {
        scheduler.setAudio(audio)
        await coordinator.handleSchedulerEvent(.audio(audio))
        await settle()
    }

    func setAudio(_ audio: ChapterAudio) {
        scheduler.setAudio(audio)
    }

    func setLink(_ link: LinkStatus) async {
        await coordinator.handleSchedulerEvent(.link(link))
        await settle()
    }

    func deliver(_ event: RendererEvent) async {
        await coordinator.handleRendererEvent(event)
        await settle()
    }

    func settle() async {
        await coordinator.settle()
    }

    /// Moves the clock and does what is due.
    func advance(to time: TimeInterval) async {
        clock.advance(to: time)
        await coordinator.runDueWork()
        await settle()
    }

    func advance(by seconds: TimeInterval) async {
        await advance(to: clock.now() + seconds)
    }

    var queue: [QueuedItem] { coordinator.queue }

    /// Puts the renderer's position at `seconds` into the queued item `index` and, when it
    /// has not started, sends its `started`.
    func play(item index: Int, atSeconds seconds: TimeInterval? = nil) async {
        let item = coordinator.queue[index]
        let start = startSeconds(of: item)
        renderer.setPosition(RenderPosition(item: item.id, sample: CanonicalAudio.sampleCount(forSeconds: seconds ?? start)))
        if !item.hasStarted { await deliver(.started(item.id)) }
    }

    /// The item's first sample, in seconds of its timeline.
    func startSeconds(of item: QueuedItem) -> TimeInterval {
        if case .cloud(let run) = item.content { return CanonicalAudio.seconds(forSamples: run.plan.startSample) }
        return 0
    }

    /// Ends the item playing (it finished) and starts the next one.
    func finishAndStartNext() async {
        guard let first = coordinator.queue.first else { return }
        if coordinator.queue.count > 1 { await play(item: 1) }
        await deliver(.finished(first.id))
    }

    var highlighted: SentencePosition? {
        coordinator.snapshot.sentence.map { SentencePosition(chapterIndex: $0.chapterIndex, sentenceIndex: $0.sentenceIndex) }
    }

    /// Opens the book, sends the healthy link and starts.
    func openAndPlay(at start: OpenPosition = .resume) async throws -> PlayStart {
        try await coordinator.open(bookID: Fixture.bookID, at: start)
        await settle()
        let started = try await coordinator.play()
        await settle()
        return started
    }

    var lifecycleEvents: [LifecycleDiagnostic.Event] {
        diagnostics.events.compactMap { if case .lifecycle(let event) = $0 { event.event } else { nil } }
    }

    var playbackEvents: [PlaybackDiagnostic.Event] {
        diagnostics.events.compactMap { if case .playback(let event) = $0 { event.event } else { nil } }
    }

    /// Startup-trace stages recorded, in order (design-2 §2.4).
    var startupStages: [StartupDiagnostic] {
        diagnostics.events.compactMap { if case .startup(let stage) = $0 { stage } else { nil } }
    }

    /// How many times the current sentence was restarted (a speed commit, a voice switch,
    /// an edit): one `retuneAnchored` stage each.
    var restarts: Int {
        startupStages.filter { $0.stage == .retuneAnchored }.count
    }

    func sentence(_ chapter: Int, _ index: Int) -> SentencePosition {
        SentencePosition(chapterIndex: chapter, sentenceIndex: index)
    }
}
