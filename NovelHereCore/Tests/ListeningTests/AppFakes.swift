import AzureTTS
import Foundation
import Listening
import ListeningContracts
import ListeningCoordinator
import Synchronization
import TTSConfig
import TTSControl

// The app's side of the facade (the audio session, Now Playing, remote commands,
// background tasks, the on-device voices) as recorders. The app target has the real ones.

final class RecordingSession: AudioSessionControlling {
    private let counts = Mutex((activations: 0, deactivations: 0))

    func activate(mixesWithOthers: Bool, diagnostics: any DiagnosticsSink) async throws(AudioSessionError) {
        counts.withLock { $0.activations += 1 }
    }

    func restoreExclusiveConfiguration(diagnostics: any DiagnosticsSink) async {}

    func deactivate(diagnostics: any DiagnosticsSink) async {
        counts.withLock { $0.deactivations += 1 }
    }

    func route() async -> AudioRoute { AudioRoute(ports: [.speaker]) }

    func shouldDeferSpeech() async -> Bool { false }
    func otherAudio() async -> OtherAudio { .none }

    var activations: Int { counts.withLock { $0.activations } }
}

final class RecordingNowPlaying: NowPlayingPublishing {
    private let published = Mutex<[NowPlayingInfo]>([])

    func publish(_ info: NowPlayingInfo) async {
        published.withLock { $0.append(info) }
    }

    func clear() async {}

    var infos: [NowPlayingInfo] { published.withLock { $0 } }
}

final class RecordingRemoteCommands: RemoteCommandConfiguring {
    func configure(_ configuration: RemoteCommandConfiguration) async {}
}

final class RecordingBackgroundTasks: BackgroundTaskRunning {
    private let state = Mutex((next: 1, open: Set<Int>()))
    /// Where the downloads' ordered stop is recorded (`beginUIKitTask`, `endUIKitTask`).
    let log: EffectLog

    init(log: EffectLog = EffectLog()) {
        self.log = log
    }

    func begin(onExpiration: @escaping @Sendable () -> Void) async -> BackgroundTaskID? {
        let id = state.withLock { state in
            defer { state.next += 1 }
            state.open.insert(state.next)
            return BackgroundTaskID(rawValue: state.next)
        }
        log.append("beginUIKitTask")
        return id
    }

    func end(_ task: BackgroundTaskID) async {
        _ = state.withLock { $0.open.remove(task.rawValue) }
        log.append("endUIKitTask")
    }

    /// UIKit tasks begun and not ended.
    var openCount: Int { state.withLock { $0.open.count } }
}

/// One ordered list of what the download fakes were asked to do, so a test can check the
/// ordered stop (design-3 §5.4): a UIKit task first, the task completed after it.
final class EffectLog: Sendable {
    private let entries = Mutex<[String]>([])

    func append(_ entry: String) {
        entries.withLock { $0.append(entry) }
    }

    var all: [String] { entries.withLock { $0 } }

    func clear() {
        entries.withLock { $0.removeAll() }
    }
}

/// `BGContinuedProcessingTask` as a test drives it: every request is pending until the test
/// attaches it (`attach`) or the test makes it expire (`expire`, as the adapter's
/// expiration handler would: a UIKit task, the stop flag, then `expired`).
final class FakeContinuedProcessing: ContinuedProcessingRunning {
    private struct State {
        var requests = 0
        var canceled: [String] = []
        var events: [String: ContinuedTaskEvents] = [:]
        var lastIdentifier: String?
        var result: ContinuedRequestResult?
    }

    private let state = Mutex(State())
    let log: EffectLog

    init(log: EffectLog) {
        self.log = log
    }

    /// The answer to the next requests; nil (the default) makes them pending.
    func answer(_ result: ContinuedRequestResult?) {
        state.withLock { $0.result = result }
    }

    func request(title: String, subtitle: String, events: ContinuedTaskEvents) async -> ContinuedRequestResult {
        log.append("submitTask")
        return state.withLock { state in
            state.requests += 1
            if let result = state.result { return result }
            let identifier = "com.chriszhong.NovelHere.buffer.test-\(state.requests)"
            state.events[identifier] = events
            state.lastIdentifier = identifier
            return .pending(identifier)
        }
    }

    /// Recorded; the request's handler can still run afterward (the race design-3 §5.3
    /// names), as `attach` shows.
    func cancelPending(_ identifier: String) {
        log.append("cancelPending")
        state.withLock { $0.canceled.append(identifier) }
    }

    var requests: Int { state.withLock { $0.requests } }
    var canceled: [String] { state.withLock { $0.canceled } }

    /// The handler runs for the latest request: the progress is read first, then `attached`.
    @discardableResult
    func attach() -> FakeContinuedTask? {
        guard let events = state.withLock({ state in state.lastIdentifier.flatMap { state.events[$0] } }) else { return nil }
        let task = FakeContinuedTask(log: log)
        let progress = events.progressNow()
        task.report(completed: progress.completed, total: progress.total)
        events.attached(task)
        return task
    }

    /// The task expires (or the card's Cancel): the adapter takes a UIKit task, raises the
    /// stop flag and calls `expired`, in that order.
    func expire(bridge: BackgroundTaskID?) {
        guard let events = state.withLock({ state in state.lastIdentifier.flatMap { state.events[$0] } }) else { return }
        log.append("expired")
        events.raiseStopFlag()
        events.expired(bridge)
    }
}

/// An attached fake task: records progress, titles and how it finished.
final class FakeContinuedTask: ContinuedTask {
    private struct State {
        var reports: [(completed: Int64, total: Int64)] = []
        var titles: [String] = []
        var subtitles: [String] = []
        var finished: Bool?
    }

    private let state = Mutex(State())
    let log: EffectLog

    init(log: EffectLog) {
        self.log = log
    }

    func report(completed: Int64, total: Int64) {
        state.withLock { $0.reports.append((completed, total)) }
    }

    func update(title: String, subtitle: String) {
        state.withLock { state in
            state.titles.append(title)
            state.subtitles.append(subtitle)
        }
    }

    func finish(success: Bool) {
        let first = state.withLock { state -> Bool in
            guard state.finished == nil else { return false }
            state.finished = success
            return true
        }
        if first { log.append("setTaskCompleted(\(success))") }
    }

    var reports: [(completed: Int64, total: Int64)] { state.withLock { $0.reports } }
    var titles: [String] { state.withLock { $0.titles } }
    var subtitles: [String] { state.withLock { $0.subtitles } }
    var finished: Bool? { state.withLock { $0.finished } }
}

/// Free space the test sets.
final class FakeFreeSpace: FreeSpaceReading {
    private let bytes = Mutex<Int64?>(10_000_000_000)
    private let readCount = Mutex(0)

    func set(_ value: Int64?) {
        bytes.withLock { $0 = value }
    }

    /// How many times the space was read.
    var reads: Int { readCount.withLock { $0 } }

    func availableForImportantUsage() -> Int64? {
        readCount.withLock { $0 += 1 }
        return bytes.withLock { $0 }
    }
}

/// Local notifications as a test sees them.
final class FakeNotifier: DownloadNotifying {
    private struct State {
        var authorization = NotificationAuthorization.authorized
        var requested = 0
        var posted: [DownloadNotification] = []
        var removed: [String] = []
    }

    private let state = Mutex(State())

    func set(_ authorization: NotificationAuthorization) {
        state.withLock { $0.authorization = authorization }
    }

    func authorization() async -> NotificationAuthorization { state.withLock { $0.authorization } }

    func requestAuthorization() async -> Bool {
        state.withLock { state in
            state.requested += 1
            state.authorization = .authorized
            return true
        }
    }

    func post(_ notice: DownloadNotification) async {
        state.withLock { $0.posted.append(notice) }
    }

    func remove(identifier: String) async {
        state.withLock { $0.removed.append(identifier) }
    }

    var posted: [DownloadNotification] { state.withLock { $0.posted } }
    var removed: [String] { state.withLock { $0.removed } }
    var requested: Int { state.withLock { $0.requested } }
}

/// One installed zh-CN voice that renders 0.1 s of a quiet tone per character (or
/// `secondsPerCharacter`), and records what it was asked to say.
final class ScriptedLocalVoices: LocalVoiceProvider {
    static let voice = LocalVoice(id: "test.voice.zh-CN.compact", name: "Tingting", language: "zh-CN", quality: .compact)
    static let samplesPerCharacter = CanonicalAudio.sampleRate / 10

    private let spoken = Mutex<[String]>([])
    private let pace = Mutex(Double(ScriptedLocalVoices.samplesPerCharacter) / Double(CanonicalAudio.sampleRate))
    private let delay = Mutex<Duration?>(nil)

    /// Seconds of tone per character (0.1 by default; the cloud's answers are 0.2 at 1x).
    var secondsPerCharacter: Double {
        get { pace.withLock { $0 } }
        set { pace.withLock { $0 = newValue } }
    }

    /// Real time each render takes before it answers (none by default): a render that
    /// outlasts the command that started it.
    var renderDelay: Duration? {
        get { delay.withLock { $0 } }
        set { delay.withLock { $0 = newValue } }
    }

    func installedVoices() async -> [LocalVoice] {
        [Self.voice]
    }

    func render(_ text: String, voiceID: String) async throws -> PCMChunk {
        try Task.checkCancellation()
        if let renderDelay { try await Task.sleep(for: renderDelay) }
        guard voiceID == Self.voice.id else { throw LocalVoiceError.voiceNotInstalled }
        let count = CanonicalAudio.sampleCount(forSeconds: Double(text.count) * secondsPerCharacter)
        spoken.withLock { $0.append(text) }
        let samples = (0..<count).map { Float(0.05 * sin(Double($0) * 2 * .pi * 220 / Double(CanonicalAudio.sampleRate))) }
        return PCMChunk(samples: samples)
    }

    var renders: [String] { spoken.withLock { $0 } }
}

/// An audio session whose `activate` waits while the test holds it closed: a command that
/// plays then keeps the coordinator's gate.
final class GatedSession: AudioSessionControlling {
    private let state = Mutex((isClosed: false, waiting: 0))

    func close() { state.withLock { $0.isClosed = true } }
    func open() { state.withLock { $0.isClosed = false } }
    var waiting: Int { state.withLock { $0.waiting } }

    func activate(mixesWithOthers: Bool, diagnostics: any DiagnosticsSink) async throws(AudioSessionError) {
        state.withLock { $0.waiting += 1 }
        defer { state.withLock { $0.waiting -= 1 } }
        for _ in 0..<5_000 where state.withLock({ $0.isClosed }) {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    func restoreExclusiveConfiguration(diagnostics: any DiagnosticsSink) async {}

    func deactivate(diagnostics: any DiagnosticsSink) async {}

    func route() async -> AudioRoute { AudioRoute(ports: [.speaker]) }

    func shouldDeferSpeech() async -> Bool { false }
    func otherAudio() async -> OtherAudio { .none }
}

/// The one-off calls of the setup and the editor (design-2 §7.4) on a scripted network: it
/// counts every request that would reach Azure, keyed or keyless, and reads the key of a
/// keyed one from the secret store at send time, as `AzureOneOffClient` does (the key then
/// exists only in that request's header, `sentKeys`). Nothing touches the network.
final class ScriptedOneOff: OneOffCloudCalling {
    enum Kind: Sendable, Equatable {
        case voiceList(host: String)
        case sample(text: String, voice: String, serverRate: String?)
        case regionCheck(host: String)
        case openAICompatibleList(url: String)
    }

    struct Sent: Sendable {
        let kind: Kind
        /// The key the request's header would carry; nil for the keyless check.
        let key: String?
    }

    private struct State {
        var secrets: (any SecretStore)?
        var sent: [Sent] = []
        var voiceList: OneOffListAnswer
        var sample: OneOffResponse
        var regionCheck = OneOffResponse(outcome: .httpStatus(401), status: 401)
        /// The answers of an OpenAI-compatible server's lists by the URL's last path
        /// component ("models", "voices"); 404 for any other.
        var lists: [String: OneOffResponse] = [:]
    }

    private let state: Mutex<State>

    init(voices: [AzureVoiceInfo] = ScriptedOneOff.voices, sampleAudio: Data = ScriptedOneOff.sampleAudio) {
        state = Mutex(State(
            voiceList: OneOffListAnswer(
                response: OneOffResponse(outcome: .complete, status: 200, contentType: "application/json"), voices: voices),
            sample: OneOffResponse(outcome: .complete, status: 200, contentType: "audio/mpeg", body: sampleAudio)))
    }

    /// What the facade's factory calls: the store the facade reads keys from.
    func bound(to secrets: any SecretStore) -> ScriptedOneOff {
        state.withLock { $0.secrets = secrets }
        return self
    }

    var sent: [Sent] { state.withLock { $0.sent } }

    /// The keys the requests' headers carried, keyless checks left out.
    var sentKeys: [String] { sent.compactMap(\.key) }

    func answerVoiceList(_ answer: OneOffListAnswer) { state.withLock { $0.voiceList = answer } }
    func answerSample(_ answer: OneOffResponse) { state.withLock { $0.sample = answer } }
    func answerRegionCheck(_ answer: OneOffResponse) { state.withLock { $0.regionCheck = answer } }
    func answerList(_ name: String, _ answer: OneOffResponse) { state.withLock { $0.lists[name] = answer } }

    func fetchVoiceList(host: String, secret: SecretReference) async -> OneOffListAnswer {
        guard let key = readKey(secret) else {
            return OneOffListAnswer(response: OneOffResponse(outcome: .neverSent(.policy), localFailure: .configUnusable))
        }
        return state.withLock { state in
            state.sent.append(Sent(kind: .voiceList(host: host), key: key))
            return state.voiceList
        }
    }

    func fetchSample(text: String, config: CloudVoiceConfig, secret: SecretReference) async -> OneOffResponse {
        let key: String?
        if config.openAICompatible?.usesKey == false {
            key = nil
        } else {
            guard let read = readKey(secret) else {
                return OneOffResponse(outcome: .neverSent(.policy), localFailure: .configUnusable)
            }
            key = read
        }
        return state.withLock { state in
            state.sent.append(Sent(kind: .sample(text: text, voice: config.voice, serverRate: config.serverRate), key: key))
            return state.sample
        }
    }

    func fetchOpenAICompatibleList(url: URL, usesKey: Bool, secret: SecretReference) async -> OneOffResponse {
        let key: String?
        if usesKey {
            guard let read = readKey(secret) else {
                return OneOffResponse(outcome: .neverSent(.policy), localFailure: .configUnusable)
            }
            key = read
        } else {
            key = nil
        }
        return state.withLock { state in
            state.sent.append(Sent(kind: .openAICompatibleList(url: url.absoluteString), key: key))
            return state.lists[url.lastPathComponent] ?? OneOffResponse(outcome: .httpStatus(404), status: 404)
        }
    }

    func checkRegion(host: String) async -> OneOffResponse {
        state.withLock { state in
            state.sent.append(Sent(kind: .regionCheck(host: host), key: nil))
            return state.regionCheck
        }
    }

    private func readKey(_ secret: SecretReference) -> String? {
        let store = state.withLock { $0.secrets }
        return (try? store?.secrets(for: secret))??.primary
    }

    /// Three voices of a region: the setup's default, a voice with styles and roles, and a
    /// Fixed Speed voice.
    static let voices: [AzureVoiceInfo] = {
        let json = """
            [{"ShortName":"zh-CN-XiaoxiaoMultilingualNeural","DisplayName":"Xiaoxiao Multilingual","LocalName":"晓晓 多语言",
              "Gender":"Female","Locale":"zh-CN","VoiceType":"Neural","Status":"GA","StyleList":["cheerful","sad"],
              "SecondaryLocaleList":["en-US"],"VoiceTag":{"ModelSeries":["Multilingual"]}},
             {"ShortName":"zh-CN-YunxiNeural","DisplayName":"Yunxi","LocalName":"云希","Gender":"Male","Locale":"zh-CN",
              "VoiceType":"Neural","Status":"GA","StyleList":["narration-relaxed"],"RolePlayList":["Boy","Narrator"]},
             {"ShortName":"zh-CN-Xiaoxiao:DragonHDLatestNeural","DisplayName":"Xiaoxiao Dragon HD Latest","Locale":"zh-CN",
              "VoiceType":"NeuralHD","Status":"GA","StyleList":["cheerful"]}]
            """
        return (try? AzureVoiceInfo.decodeList(Data(json.utf8))) ?? []
    }()

    /// Real Azure audio (`Fixtures/A_80_run1.mp3`): a sample answer that decodes and is audible.
    static let sampleAudio: Data = (try? Data(contentsOf: TestContent.fixtures.appendingPathComponent("A_80_run1.mp3"))) ?? Data()
}
