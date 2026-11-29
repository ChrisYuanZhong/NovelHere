import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSConfig
import TTSControl
import TTSPlanning

// The contracts are written to be implemented by actors (the store, the renderer) and by
// lock-protected classes (the provider). These minimal conformers are compiled under strict
// concurrency: if a requirement could not be met by an actor, this file would not build.
// The scripted provider and the growing byte source are also the smallest statement of the
// two rules a real implementation is most likely to get wrong.

/// A byte source that grows, as a response that is still arriving does.
private actor GrowingBytes: PieceByteSource {
    private var data = Data()
    private var ended = false
    private var removed = false
    private var waiters: [UInt64: CheckedContinuation<Void, Never>] = [:]
    private var lastWaiter: UInt64 = 0

    /// Readers suspended at the end of the bytes right now.
    var waitingReaders: Int { waiters.count }

    func append(_ more: Data) {
        data.append(more)
        wakeAll()
    }

    func end(keeping byteCount: Int? = nil) {
        if let byteCount { data = data.prefix(byteCount) }
        ended = true
        wakeAll()
    }

    func remove() {
        removed = true
        ended = true
        wakeAll()
    }

    private func wakeAll() {
        let waiting = waiters
        waiters = [:]
        for waiter in waiting.values { waiter.resume() }
    }

    private func wake(_ id: UInt64) {
        waiters.removeValue(forKey: id)?.resume()
    }

    /// Returns when something changed or the waiting task was cancelled.
    private func waitForChange() async {
        lastWaiter += 1
        let id = lastWaiter
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // The handler found nothing to wake if it ran before this point.
                if Task.isCancelled { continuation.resume() } else { waiters[id] = continuation }
            }
        } onCancel: {
            Task { await self.wake(id) }
        }
    }

    func read(at offset: Int, maxLength: Int) async throws -> Data {
        while true {
            try Task.checkCancellation()
            if removed { throw PieceReadError.removed }
            if offset < data.count { return data.subdata(in: offset..<min(data.count, offset + max(maxLength, 1))) }
            if ended { return Data() }
            await waitForChange()
        }
    }

    func progress() -> PieceByteProgress {
        PieceByteProgress(availableBytes: data.count, hasEnded: ended)
    }
}

private actor MemorySink: PieceSink {
    nonisolated let pieceID: UUID
    nonisolated let bytes: any PieceByteSource
    let storage: GrowingBytes
    private var planned: StoredPiece
    private var isSealed = false
    private var isClosed = false

    init(planned: StoredPiece) {
        let storage = GrowingBytes()
        self.storage = storage
        bytes = storage
        pieceID = planned.id
        self.planned = planned
    }

    func append(_ data: Data) async throws {
        guard !isSealed, !isClosed else { throw PieceWriteError.closed }
        await storage.append(data)
    }

    func seal() async {
        guard !isSealed, !isClosed else { return }
        isSealed = true
        await storage.end()
    }

    func finish(_ timing: PieceTiming) async throws -> StoredPiece {
        guard !isClosed else { throw PieceWriteError.closed }
        isClosed = true
        await storage.end()
        let size = await storage.progress().availableBytes
        return PieceRecord(piece: planned, fileName: "memory", state: .partial).completed(timing: timing, byteCount: size).piece
    }

    func fail(keeping salvage: SalvagedAudio?) async throws -> StoredPiece? {
        guard !isClosed else { throw PieceWriteError.closed }
        guard let salvage else {
            isClosed = true
            await storage.remove()
            return nil
        }
        guard salvage.byteCount <= (await storage.progress().availableBytes), !salvage.sentences.isEmpty else {
            throw PieceWriteError.invalidSalvage
        }
        isClosed = true
        await storage.end(keeping: salvage.byteCount)
        return PieceRecord(piece: planned, fileName: "memory", state: .partial).salvaged(salvage).piece
    }

    func failAsUnusable() async throws {
        guard !isClosed else { throw PieceWriteError.closed }
        isClosed = true
        await storage.remove()
    }
}

/// Emits a scripted response. As the contract demands, the transfer runs in a task of the
/// provider's own, pushes every event at the receiver and belongs to no consumer.
private final class ScriptedProvider: CloudSpeechProvider, ReachabilityProbing {
    let script: [SynthesisEvent]

    init(script: [SynthesisEvent]) {
        self.script = script
    }

    func synthesize(_ request: SynthesisRequest, to receiver: any SynthesisReceiver) {
        let script = script
        Task.detached {
            for event in script {
                receiver.receive(event)
                await Task.yield()
            }
        }
    }

    func cancel(_ id: SynthesisRequestID) {}

    func probe(_ request: ProbeRequest) async -> ProbeResult {
        .answered(status: 401, roundTripSeconds: 0.09)
    }
}

/// Plays nothing; keeps the mode, the queue and the subscribers the contract describes.
private actor SilentRenderer: AudioRenderer {
    private var subscribers: [AsyncStream<RendererEvent>.Continuation] = []
    private var queue: [RenderItem] = []
    /// The item at the head of the queue has had its `started`.
    private var headHasStarted = false
    private var isPlaying = false
    private(set) var rate = PlaybackRate.normal
    private(set) var outputGain: Float = 1

    private func send(_ event: RendererEvent) {
        for subscriber in subscribers { subscriber.yield(event) }
    }

    private func startHeadIfPlaying() {
        guard isPlaying, !headHasStarted, let head = queue.first else { return }
        headHasStarted = true
        send(.started(head.id))
    }

    func events() -> AsyncStream<RendererEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: RendererEvent.self, bufferingPolicy: .unbounded)
        subscribers.append(continuation)
        return stream
    }

    func prepare() {}

    func rebuild() {
        let last = position()
        stop()
        isPlaying = false
        send(.engineReset(lastPosition: last))
    }

    func enqueue(_ item: RenderItem) {
        queue.append(item)
        startHeadIfPlaying()
    }

    func truncate(_ item: RenderItemID, atSample sample: Int) {
        if let index = queue.firstIndex(where: { $0.id == item }) { queue[index].endSample = sample }
    }

    func play() {
        isPlaying = true
        startHeadIfPlaying()
    }

    func pause() { isPlaying = false }

    func stop() {
        queue = []
        headHasStarted = false
    }

    func setRate(_ rate: Double) { self.rate = PlaybackRate.clamped(rate) }
    func setOutputGain(_ gain: Float, rampSeconds: TimeInterval) { outputGain = min(max(gain, 0), 1) }
    func position() -> RenderPosition? { queue.first.map { RenderPosition(item: $0.id, sample: 0) } }
    var isEngineRunning: Bool { isPlaying }
}

private struct OneVoice: LocalVoiceProvider, NetworkPathMonitoring {
    func installedVoices() -> [LocalVoice] {
        [LocalVoice(id: "com.apple.voice.compact.zh-CN.Tingting", name: "Tingting", language: "zh-CN", quality: .compact)]
    }

    func render(_ text: String, voiceID: String) throws -> PCMChunk {
        guard voiceID == "com.apple.voice.compact.zh-CN.Tingting" else { throw LocalVoiceError.voiceNotInstalled }
        return PCMChunk(samples: [Float](repeating: 0, count: CanonicalAudio.sampleCount(forSeconds: 0.2) * text.count))
    }

    func reports() -> AsyncStream<NetworkPathReport> {
        AsyncStream { continuation in
            continuation.yield(NetworkPathReport(path: .none))
            continuation.finish()
        }
    }
}

@Suite struct ContractShapeTests {
    static let voice = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", outputFormat: "audio-24khz-48kbitrate-mono-mp3")

    static func planned() -> StoredPiece {
        StoredPiece(
            bookID: "book", chapterIndex: 0, utf16Range: 0..<20,
            sentences: [
                .init(utf16Range: 0..<10, hash: SentenceHash(ttsText: "one")),
                .init(utf16Range: 10..<20, hash: SentenceHash(ttsText: "two")),
            ],
            fingerprint: voice, duration: 0, byteCount: 0, createdAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    static func request(_ fixture: GateFixture) throws -> SynthesisRequest {
        SynthesisRequest(
            token: try #require(fixture.textToken()), text: "自己写的一句话。", config: GateFixture.config,
            secret: SecretReference(configID: GateFixture.configID))
    }

    /// Reads a piece from byte 0 to its end, as a decoder or the analysis pass does.
    static func readToEnd(_ bytes: any PieceByteSource, blockSize: Int = 100) async throws -> Data {
        var received = Data()
        while true {
            let more = try await bytes.read(at: received.count, maxLength: blockSize)
            if more.isEmpty { return received }
            received.append(more)
        }
    }

    /// PLAN 6.7 rule 5 in terms of the contracts, in the order the scheduler works: the
    /// sink is opened when an audio answer starts, bytes land in it although the reader
    /// that wanted them first has gone away, the sink is sealed when the provider is done,
    /// the analysis then reads the bytes to their end, and only its result settles the
    /// piece.
    @Test func aResponseIsAnalysedToItsEndBeforeThePieceIsSettled() async throws {
        let fixture = GateFixture()
        let frame = Data(repeating: 0x55, count: 144)
        let complete = SynthesisCompletion(
            report: AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: 432),
            timing: SynthesisTiming(startedAt: 0, responseStartedAt: 0.2, firstByteAt: 0.2, finishedAt: 0.5))
        let provider: any CloudSpeechProvider = ScriptedProvider(script: [
            .responseStarted(ResponseHead(status: 200, contentType: "audio/mpeg")),
            .bytes(frame), .bytes(frame), .bytes(frame), .finished(complete),
        ])
        let events = SynthesisEventQueue()
        provider.synthesize(try Self.request(fixture), to: events)

        var opened: MemorySink?
        var impatient: Task<Data, any Error>?
        var patient: Task<Data, any Error>?
        var terminal: SynthesisCompletion?
        while let event = try await events.next() {
            switch event {
            case .responseStarted(let head):
                #expect(head.status == 200)
                #expect(head.isAudio)
                let sink = MemorySink(planned: Self.planned())
                opened = sink
                // A listener that gives up after the first frame, and one that plays the
                // whole piece from its start while it arrives.
                impatient = Task { try await sink.bytes.read(at: 0, maxLength: 144) }
                patient = Task { try await Self.readToEnd(sink.bytes) }
            case .bytes(let data):
                try await #require(opened).append(data)
            case .finished(let completion):
                terminal = completion
            }
        }
        let sink: any PieceSink = try #require(opened)
        #expect(try await #require(impatient).value.count == 144)
        #expect(try #require(terminal).outcome() == .complete)
        #expect(await sink.bytes.progress() == PieceByteProgress(availableBytes: 432, hasEnded: false))

        await sink.seal()
        await sink.seal()
        #expect(await sink.bytes.progress() == PieceByteProgress(availableBytes: 432, hasEnded: true))
        await #expect(throws: PieceWriteError.closed) { try await sink.append(frame) }
        // The piece is not settled, and the bytes can be read to their end all the same:
        // this is what gives `finish` its timing.
        let analysed = try await Self.readToEnd(sink.bytes, blockSize: 4_096)
        #expect(try await #require(patient).value == analysed)
        let timing = PieceTiming(duration: MP3StreamFormat.azureDefault.duration(ofBytes: analysed.count), speechLevelDBFS: -21)

        let stored = try await sink.finish(timing)
        #expect(stored.byteCount == 432)
        #expect(abs(stored.duration - 0.072) < 1e-12)
        await #expect(throws: PieceWriteError.closed) { try await sink.append(frame) }
        await #expect(throws: PieceWriteError.closed) { try await sink.fail(keeping: nil) }
        await sink.seal()
        #expect(await sink.bytes.progress() == PieceByteProgress(availableBytes: 432, hasEnded: true))
    }

    @Test func aCutResponseKeepsItsSalvageAndEndsThere() async throws {
        let sink = MemorySink(planned: Self.planned())
        try await sink.append(Data(repeating: 0x55, count: 1_000))
        await sink.seal()
        // The received part can be analysed: it ends where the response was cut.
        #expect(try await Self.readToEnd(sink.bytes).count == 1_000)
        let tooMuch = SalvagedAudio(
            utf16Range: 0..<10, sentences: Array(Self.planned().sentences.prefix(1)), byteCount: 1_152,
            timing: PieceTiming(duration: 0.192))
        await #expect(throws: PieceWriteError.invalidSalvage) { try await sink.fail(keeping: tooMuch) }
        var salvage = tooMuch
        salvage.byteCount = 864
        salvage.timing.duration = 0.144
        let kept = try #require(try await sink.fail(keeping: salvage))
        #expect(kept.byteCount == 864)
        #expect(kept.sentences.count == 1)
        #expect(kept.utf16Range == 0..<10)
        // A reader past the cut sees the end of the piece, not an error.
        #expect(try await sink.bytes.read(at: 1_000, maxLength: 10).isEmpty)
        #expect(try await sink.bytes.read(at: 0, maxLength: 2_000).count == 864)
    }

    /// A cut that arrives while nobody sealed the sink still wakes a reader waiting past it.
    @Test func failingAnUnsealedSinkEndsItsReaders() async throws {
        let sink = MemorySink(planned: Self.planned())
        try await sink.append(Data(repeating: 0x55, count: 1_000))
        let reader = Task { try await sink.bytes.read(at: 1_000, maxLength: 10) }
        let salvage = SalvagedAudio(
            utf16Range: 0..<10, sentences: Array(Self.planned().sentences.prefix(1)), byteCount: 864,
            timing: PieceTiming(duration: 0.144))
        let contract: any PieceSink = sink
        try await contract.fail(keeping: salvage)
        #expect(try await reader.value.isEmpty)
    }

    @Test func aDiscardedPieceIsGoneForItsReaders() async throws {
        let sink = MemorySink(planned: Self.planned())
        try await sink.append(Data(repeating: 0x55, count: 100))
        let waiting = Task { try await sink.bytes.read(at: 100, maxLength: 10) }
        #expect(try await sink.fail(keeping: nil) == nil)
        await #expect(throws: PieceReadError.removed) { try await waiting.value }
        await #expect(throws: PieceReadError.removed) { try await sink.bytes.read(at: 0, maxLength: 10) }
    }

    /// A whole silent response: the sink ends without keeping anything, its readers learn
    /// that the piece is gone, and no second ending is accepted.
    @Test func anUnusableResponseEndsTheSinkWithNothingKept() async throws {
        let sink: any PieceSink = MemorySink(planned: Self.planned())
        try await sink.append(Data(repeating: 0x55, count: 100))
        let waiting = Task { try await sink.bytes.read(at: 100, maxLength: 10) }
        try await sink.failAsUnusable()
        await #expect(throws: PieceReadError.removed) { try await waiting.value }
        await #expect(throws: PieceWriteError.closed) { try await sink.failAsUnusable() }
        await #expect(throws: PieceWriteError.closed) { try await sink.fail(keeping: nil) }
    }

    /// A decoder whose task is cancelled while it waits for bytes of a stalled response
    /// (the renderer's `stop`) returns; it does not hang until the next byte.
    @Test func aCancelledReaderReturnsWhileItIsSuspended() async throws {
        let sink = MemorySink(planned: Self.planned())
        try await sink.append(Data(repeating: 0x55, count: 100))
        let outcome = Flag()
        let reader = Task {
            do {
                _ = try await sink.bytes.read(at: 100, maxLength: 10)
            } catch is CancellationError {
                outcome.set()
            }
        }
        #expect(await eventually { await sink.storage.waitingReaders == 1 })
        reader.cancel()
        #expect(await eventually { outcome.isSet })
        #expect(await sink.storage.waitingReaders == 0)
        // Another reader of the same piece is not disturbed, and neither is the writer.
        try await sink.append(Data(repeating: 0x66, count: 50))
        #expect(try await sink.bytes.read(at: 100, maxLength: 10).count == 10)
        // A task that is already cancelled does not start to wait.
        let late = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await sink.bytes.read(at: 150, maxLength: 10)
        }
        await #expect(throws: CancellationError.self) { try await late.value }
    }

    /// The reason events are pushed: the task that consumes them can be cancelled (a seek,
    /// a view that went away) while the request runs on and is billed. Nothing that
    /// arrives afterwards is lost, and the terminal event still comes.
    @Test func eventsThatArriveAfterTheirReaderWasCancelledAreNotLost() async throws {
        let events = SynthesisEventQueue()
        let head = ResponseHead(status: 200, contentType: "audio/mpeg")
        let completion = SynthesisCompletion(
            report: AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: 3),
            timing: SynthesisTiming(startedAt: 0, finishedAt: 1))
        events.receive(.responseStarted(head))
        let seenByFirst = Collected<SynthesisEvent>()
        let first = Task {
            while let event = try await events.next() { seenByFirst.append(event) }
        }
        #expect(await eventually { seenByFirst.values.count == 1 })
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }

        // The response keeps arriving with nobody waiting for it.
        events.receive(.bytes(Data([1, 2, 3])))
        events.receive(.finished(completion))
        // Nothing follows the terminal event.
        events.receive(.bytes(Data([9])))

        var seenBySecond: [SynthesisEvent] = []
        while let event = try await events.next() { seenBySecond.append(event) }
        #expect(seenByFirst.values == [.responseStarted(head)])
        #expect(seenBySecond == [.bytes(Data([1, 2, 3])), .finished(completion)])
        #expect(try await events.next() == nil)
    }

    @Test func aWaitingReaderGetsEachEventAsItArrives() async throws {
        let fixture = GateFixture()
        let failed = SynthesisCompletion(
            report: AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 429),
            hints: ServerHints(retryAfter: 30), timing: SynthesisTiming(startedAt: 0, finishedAt: 0.2))
        let script: [SynthesisEvent] = [.responseStarted(ResponseHead(status: 429, retryAfterSeconds: 30)), .finished(failed)]
        let provider: any CloudSpeechProvider = ScriptedProvider(script: script)
        let events = SynthesisEventQueue()
        let reader = Task {
            var seen: [SynthesisEvent] = []
            while let event = try await events.next() { seen.append(event) }
            return seen
        }
        provider.synthesize(try Self.request(fixture), to: events)
        #expect(try await reader.value == script)
        // A rejected request never opened a sink: there is no row and no file to undo.
        #expect(failed.outcome() == .httpStatus(429))
    }

    @Test func rendererKeepsItsModeAcrossStopAndLosesItOnAReset() async throws {
        let renderer = SilentRenderer()
        let contract: any AudioRenderer = renderer
        let speech = PCMChunk(samples: [Float](repeating: 0, count: 4_800))
        let first = RenderItem(source: InMemoryPCMSource(speech), fadeInSamples: 240, gain: 0.8)
        let second = RenderItem(source: InMemoryPCMSource(speech))
        let third = RenderItem(source: InMemoryPCMSource(speech))

        try await contract.prepare()
        var events = await contract.events().makeAsyncIterator()
        var late = await contract.events().makeAsyncIterator()
        #expect(await contract.position() == nil)
        #expect(await !contract.isEngineRunning)
        await contract.enqueue(first)
        await contract.setRate(9)
        #expect(await renderer.rate == PlaybackRate.range.upperBound)
        try await contract.play()
        // What the play handler reads before it reports "playing".
        #expect(await contract.isEngineRunning)
        #expect(await events.next() == .started(first.id))
        #expect(await contract.position() == RenderPosition(item: first.id, sample: 0))

        // A seek: the queue goes, the mode stays, the next item starts by itself.
        await contract.stop()
        #expect(await contract.position() == nil)
        await contract.enqueue(second)
        #expect(await events.next() == .started(second.id))

        // A fade-out for the sleep timer, then the level is put back.
        await contract.setOutputGain(0, rampSeconds: 1.5)
        #expect(await renderer.outputGain == 0)
        await contract.pause()
        #expect(await !contract.isEngineRunning)
        await contract.setOutputGain(7, rampSeconds: 0)
        #expect(await renderer.outputGain == 1)

        // Media services were reset: the coordinator asks for a new graph.
        try await contract.play()
        await contract.rebuild()
        #expect(await events.next() == .engineReset(lastPosition: RenderPosition(item: second.id, sample: 0)))
        #expect(await contract.position() == nil)
        // The renderer is paused now: nothing starts until `play`.
        await contract.stop()
        await contract.enqueue(third)
        try await contract.play()
        #expect(await events.next() == .started(third.id))

        // Every subscriber got every event since it subscribed.
        var seenLate: [RendererEvent] = []
        for _ in 0..<4 { if let event = await late.next() { seenLate.append(event) } }
        #expect(seenLate == [
            .started(first.id), .started(second.id),
            .engineReset(lastPosition: RenderPosition(item: second.id, sample: 0)), .started(third.id),
        ])
    }

    @Test func probeVoicesAndPathMonitorAreUsableThroughTheirProtocols() async throws {
        let voices: any LocalVoiceProvider = OneVoice()
        let voice = try #require(await voices.installedVoices().first)
        let speech = try await voices.render("一二三", voiceID: voice.id)
        #expect(speech.startSample == 0)
        #expect(abs(speech.duration - 0.6) < 1e-9)
        await #expect(throws: LocalVoiceError.voiceNotInstalled) { try await voices.render("一", voiceID: "gone") }

        let probing: any ReachabilityProbing = ScriptedProvider(script: [])
        let probe = await probing.probe(ProbeRequest(session: SessionKey(host: GateFixture.host, generation: 1)))
        #expect(ReachabilityCheck.verdict(for: probe.check) == .passed(roundTripSeconds: 0.09))

        let monitor: any NetworkPathMonitoring = OneVoice()
        var reports: [NetworkPathReport] = []
        for await report in monitor.reports() { reports.append(report) }
        #expect(reports == [NetworkPathReport(path: .none)])
        // PLAN 6.8: Premium, Enhanced, compact, super-compact, best first.
        #expect(LocalVoice.Quality.allCases.sorted(by: >) == [.premium, .enhanced, .compact, .superCompact])
    }
}
