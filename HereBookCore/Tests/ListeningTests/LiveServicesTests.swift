import AzureTTS
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Playback
import Synchronization
import Testing
import TTSConfig
import TTSControl
@testable import Listening
@testable import ListeningScheduler

/// The facade with the real Azure provider, check and path monitor (PLAN 12 "live Azure
/// smoke tests"). Runs only with `HEREBOOK_LIVE_AZURE=1`. The voice, with its key, is read
/// at run time from the gitignored `TestFixtures/azure-tts.local.json` with the DEBUG fixture
/// loader (`LocalAzureFixture`, decision 87) and added with the facade's Add Voice, its key
/// into an in-memory secret store; nothing of it is printed.
///
/// Allowance per run: at most 2 text requests (a third would be held unsent by
/// `LiveAllowance`) over about 124 Chinese characters of Lu Xun's 故乡 (public domain,
/// `Spikes/azure-measure/passages.txt`), under 400 counted characters. Prints sizes and
/// timings only.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HEREBOOK_LIVE_AZURE"] == "1"), .timeLimit(.minutes(1)))
struct LiveServicesTests {
    static let fixture = TestContent.repository.appendingPathComponent("TestFixtures/azure-tts.local.json")
    /// The opening of the story: three paragraphs, four sentences.
    static let passage = [
        "我冒了严寒，回到相隔二千余里，别了二十余年的故乡去。",
        "时候既然是深冬；渐近故乡时，天气又阴晦了，冷风吹进船舱中，呜呜的响，从篷隙向外一望，"
            + "苍黄的天底下，远近横着几个萧索的荒村，没有一些活气。我的心禁不住悲凉起来了。",
        "阿！这不是我二十年来时时记得的故乡？",
    ].joined(separator: "\n")

    @Test func aChapterPlaysFromTheRealService() async throws {
        #expect(Self.passage.count <= 150)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hb-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemorySecretStore()
        let clock = SystemListeningClock()
        let cloud = LiveAllowance(AzureSpeechClient(secrets: secrets, clock: clock), maxRequests: 2)
        let renderer = EngineAudioRenderer(offlineMaximumFrameCount: 512)
        let services = try await HereBookServices.launch(HereBookServices.Environment(
            applicationSupport: directory, secrets: secrets, pathMonitor: SystemNetworkPathMonitor(),
            makeRenderer: { renderer }, localVoices: ScriptedLocalVoices(), session: RecordingSession(),
            nowPlaying: RecordingNowPlaying(), remoteCommands: RecordingRemoteCommands(),
            backgroundTasks: RecordingBackgroundTasks(), clock: clock, cloud: cloud))
        try await services.giveCloudConsent()

        let voice = try #require(LocalAzureFixture.voices(in: Data(contentsOf: Self.fixture)).first)
        let id = try await services.addAzureVoice(AzureVoiceSetup(
            name: voice.name, key: voice.key, config: voice.config, laterRequestSize: voice.config.maxRequestCharacters))
        let file = directory.appendingPathComponent("passage.txt")
        try Data(Self.passage.utf8).write(to: file)
        let book = try await services.importBook(from: file).book
        try await services.coordinator.open(bookID: book.id, at: .bookStart)

        let wall = ContinuousClock()
        let start = wall.now
        #expect(try await services.coordinator.play() == .waitingForCloud)
        var playedAt: Duration?
        var renderedSeconds: TimeInterval = 0
        // Real time: render as much audio as the wall clock moves, until both pieces are in.
        while wall.now - start < .seconds(40) {
            try await Task.sleep(for: .milliseconds(50))
            renderedSeconds += Double(await renderer.renderOffline(frameCount: 1_200).count) / 24_000
            if playedAt == nil, services.coordinator.snapshot.state == .playing { playedAt = wall.now - start }
            if cloud.finished.count == min(cloud.sent, 2), cloud.sent == 2, renderedSeconds > 3 { break }
        }
        await services.scheduler.idle()

        #expect(cloud.sent == 2)
        #expect(cloud.held == 0)
        let fingerprint = try #require(secrets.secrets(for: SecretReference(configID: id))?.keyFingerprint)
        for transfer in cloud.finished {
            #expect(transfer.status == 200)
            #expect(transfer.chunks > 1)
        }
        let rows = try services.database.audioPieces.summaries(bookID: book.id).filter { $0.state == .complete }
        #expect(rows.count == 2)
        let records = try rows.compactMap { try services.database.audioPieces.record(id: $0.id) }
        let first = try #require(records.first { $0.piece.utf16Range.lowerBound == 0 })
        let boundaries = (first.piece.sentenceOffsets ?? []).dropFirst()
        #expect(!boundaries.isEmpty)
        #expect(boundaries.allSatisfy { $0.isEntryPoint })
        let ledger = try #require(await services.scheduler.ledger(forKey: fingerprint))
        let totals = await ledger.totals()
        #expect(totals.committed == cloud.counted)
        #expect(totals.lost == 0 && totals.pending == 0)
        #expect(cloud.counted <= 400)
        #expect(playedAt != nil)

        let answers = cloud.finished.map { "\($0.status) \($0.bytes) bytes in \($0.chunks) chunks, \(Int($0.seconds * 1_000)) ms" }
        let pieces = records.map { record in
            let confidences = (record.piece.sentenceOffsets ?? []).map { String(format: "%.2f", $0.confidence) }
            return String(format: "%.2f s", record.piece.duration)
                + ", \(record.piece.sentences.count) sentences, confidences \(confidences.joined(separator: "/"))"
        }
        print(
            "LIVE facade: \(cloud.sent) requests of \(cloud.characters) characters, \(cloud.counted) counted;",
            "answers \(answers); pieces \(pieces);",
            "playing after \(playedAt.map { "\($0)" } ?? "never"), \(String(format: "%.1f", renderedSeconds)) s rendered")
    }
}

/// The real provider behind a hard allowance: at most `maxRequests` text requests are
/// passed on; any further one is held unsent and unanswered (never "failed", which the
/// scheduler would offer again at once). Records what came back, without any of its bytes.
final class LiveAllowance: CloudSpeechProvider, ReachabilityProbing {
    struct Transfer: Sendable {
        var status = 0
        var bytes = 0
        var chunks = 0
        var seconds: TimeInterval = 0
    }

    private struct State {
        var sent = 0
        var held = 0
        var characters = 0
        var counted = 0
        var finished: [Transfer] = []
    }

    private let inner: AzureSpeechClient
    private let maxRequests: Int
    private let state = Mutex(State())

    init(_ inner: AzureSpeechClient, maxRequests: Int) {
        self.inner = inner
        self.maxRequests = maxRequests
    }

    func synthesize(_ request: SynthesisRequest, to receiver: any SynthesisReceiver) {
        let allowed = state.withLock { state -> Bool in
            guard state.sent < maxRequests else {
                state.held += 1
                return false
            }
            state.sent += 1
            state.characters += request.text.count
            state.counted += BillableCounter.count(text: request.text, config: request.config)
            return true
        }
        guard allowed else { return }
        inner.synthesize(request, to: Recorder(inner: receiver, owner: self))
    }

    func cancel(_ id: SynthesisRequestID) {
        inner.cancel(id)
    }

    func setPriority(_ priority: TransportPriority, of id: SynthesisRequestID) {
        inner.setPriority(priority, of: id)
    }

    func probe(_ request: ProbeRequest) async -> ProbeResult {
        await inner.probe(request)
    }

    var sent: Int { state.withLock { $0.sent } }
    var held: Int { state.withLock { $0.held } }
    var characters: Int { state.withLock { $0.characters } }
    var counted: Int { state.withLock { $0.counted } }
    var finished: [Transfer] { state.withLock { $0.finished } }

    fileprivate func note(_ transfer: Transfer) {
        state.withLock { $0.finished.append(transfer) }
    }

    private final class Recorder: SynthesisReceiver {
        let inner: any SynthesisReceiver
        let owner: LiveAllowance
        private let transfer = Mutex(Transfer())

        init(inner: any SynthesisReceiver, owner: LiveAllowance) {
            self.inner = inner
            self.owner = owner
        }

        func receive(_ event: SynthesisEvent) {
            switch event {
            case .responseStarted(let head):
                transfer.withLock { $0.status = head.status }
            case .bytes(let data):
                transfer.withLock {
                    $0.bytes += data.count
                    $0.chunks += 1
                }
            case .finished(let completion):
                let done = transfer.withLock { transfer -> Transfer in
                    transfer.seconds = completion.timing.totalSeconds
                    return transfer
                }
                owner.note(done)
            }
            inner.receive(event)
        }
    }
}
