import CoreModel
import Foundation
import ListeningContracts
import Synchronization
import Testing
import TTSConfig
import TTSControl
@testable import AzureTTS

/// Made-up values. The key has the shape of a subscription key and is none.
enum Fake {
    static let key = "feedc0de" + String(repeating: "0a1b2c3d", count: 3)
    static let configID = "primary"
    static let config = AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural")
    static let host = HostKey(config.host)
    /// My own sentence, not from any book.
    static let text = "今天的测试句子很短，只为了让请求里有可以朗读的内容。"
    static let playing = AudioDemand(isPlaying: true, bufferedSeconds: 0)

    static func secrets(key: String = key) -> InMemorySecretStore {
        InMemorySecretStore(configID: configID, key: key)
    }

    /// Bytes that stand for audio. Nothing in this module decodes them.
    static func audio(_ count: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    }
}

/// A real `CloudGate` with one config, driven far enough to hand out text tokens, which is
/// the only way to build a `SynthesisRequest`.
struct GateFixture {
    var gate = CloudGate<String>()
    let clock = ManualTimeSource(start: 1_000)
    let limiter: SlidingWindowRateLimiter
    let host: HostKey

    init(host: HostKey = Fake.host) {
        self.host = host
        limiter = SlidingWindowRateLimiter(clock: clock)
        gate.register(Fake.configID, host: host, hasSucceededBefore: true)
        gate.pathChanged(to: .available(NetworkIdentity(primary: NetworkInterface(kind: .wifi, name: "en0"))), now: clock.now())
    }

    /// Check passed where one is owed, limiter slot taken, text begun.
    mutating func textToken() throws -> TextToken<String> {
        var action = gate.nextAction(for: Fake.configID, now: clock.now(), demand: Fake.playing, userSize: 300)
        if case .runReachabilityCheck(let permit) = action {
            guard let check = gate.beginCheck(permit, now: clock.now()) else { throw FixtureError.noPermit }
            gate.finishCheck(check, result: .answered(status: 401, roundTripSeconds: 0.1), now: clock.now())
            action = gate.nextAction(for: Fake.configID, now: clock.now(), demand: Fake.playing, userSize: 300)
        }
        guard case .sendText(let permit) = action,
              case .granted(let ticket) = limiter.tryAcquire(.playback, isPlaying: true, bufferedSeconds: 0) else {
            throw FixtureError.noPermit
        }
        guard let token = gate.beginText(permit, characters: 40, counted: 100, ticket: ticket, now: clock.now()) else {
            throw FixtureError.noPermit
        }
        return token
    }

    /// Ends `token` as a complete response and moves to another network, after which the
    /// gate hands out a higher session generation.
    mutating func tokenAfterNetworkChange(finishing token: TextToken<String>) throws -> TextToken<String> {
        clock.advance(by: 2)
        _ = gate.finishText(token, result: .complete(), now: clock.now())
        gate.pathChanged(
            to: .available(NetworkIdentity(primary: NetworkInterface(kind: .cellular, name: "pdp_ip0"))), now: clock.now())
        clock.advance(by: 2)
        return try textToken()
    }

    enum FixtureError: Error {
        case noPermit
    }
}

/// A client pointed at a loopback server, and the requests to send through it.
struct Harness {
    let client: AzureSpeechClient
    let token: TextToken<String>
    /// The metrics of every finished task, as URLSession delivered them.
    let metrics = Collected<URLSessionTaskMetrics>()

    init(port: Int, secrets: any SecretStore = Fake.secrets(), clock: any TimeSource = SystemTimeSource()) throws {
        var fixture = GateFixture()
        token = try fixture.textToken()
        let metrics = metrics
        client = AzureSpeechClient(
            secrets: secrets, clock: clock, endpoint: EndpointOverride(scheme: "http", host: "127.0.0.1", port: port),
            metricsObserver: { metrics.append($0) })
    }

    /// The facts of each finished task's transactions, read from URLSession's own metrics.
    var transactions: [[TransactionFacts]] {
        metrics.values.map { $0.transactionMetrics.map(TransactionFacts.init(measured:)) }
    }

    func request(
        text: String = Fake.text, config: AzureVoiceConfig = Fake.config, idleSeconds: TimeInterval = 10,
        network: NetworkAllowance = .unrestricted, token: TextToken<String>? = nil
    ) -> SynthesisRequest {
        var timeouts = TextRequestTimeouts()
        timeouts.idleSeconds = idleSeconds
        return SynthesisRequest(
            token: token ?? self.token, text: text, config: config, secret: SecretReference(configID: Fake.configID),
            network: network, timeouts: timeouts)
    }

    /// Sends `request` and waits for all of its events.
    func run(_ request: SynthesisRequest) async throws -> Transcript {
        let queue = SynthesisEventQueue()
        client.synthesize(request, to: queue)
        return try await Transcript(draining: queue)
    }

    var checkRequest: ProbeRequest {
        ProbeRequest(session: SessionKey(host: token.host, session: token.session))
    }
}

/// The events of one request, taken apart.
struct Transcript {
    var events: [SynthesisEvent] = []

    init(draining queue: SynthesisEventQueue) async throws {
        while let event = try await queue.next() { events.append(event) }
    }

    var heads: [ResponseHead] {
        events.compactMap { if case .responseStarted(let head) = $0 { head } else { nil } }
    }

    var bytes: Data {
        events.reduce(into: Data()) { if case .bytes(let data) = $1 { $0.append(data) } }
    }

    var chunkCount: Int {
        events.count { if case .bytes = $0 { true } else { false } }
    }

    var completions: [SynthesisCompletion] {
        events.compactMap { if case .finished(let completion) = $0 { completion } else { nil } }
    }

    /// The one terminal event, which must be the last.
    func completion(sourceLocation: SourceLocation = #_sourceLocation) throws -> SynthesisCompletion {
        #expect(completions.count == 1, sourceLocation: sourceLocation)
        guard case .finished(let completion) = events.last else {
            Issue.record("the last event is not finished", sourceLocation: sourceLocation)
            throw GateFixture.FixtureError.noPermit
        }
        return completion
    }
}

/// Something a test opens once for a script, or a script for a test, to wait on. Waiting
/// is bounded, so a mistake in a test fails it instead of hanging the run.
final class Signal: Sendable {
    private let opened = Mutex(false)

    var isOpen: Bool { opened.withLock { $0 } }

    func open() {
        opened.withLock { $0 = true }
    }

    /// Returns when the signal is open; records an issue when that takes over ten seconds.
    func wait(sourceLocation: SourceLocation = #_sourceLocation) async {
        if await !hold() { Issue.record("the signal was never opened", sourceLocation: sourceLocation) }
    }

    /// For server scripts, which hold a connection until the test is done with it: returns
    /// true when the signal is open, false after ten seconds or when the task is cancelled.
    @discardableResult
    func hold() async -> Bool {
        for _ in 0..<5_000 {
            if isOpen { return true }
            do { try await Task.sleep(for: .milliseconds(2)) } catch { return isOpen }
        }
        return isOpen
    }
}

/// Values collected from another thread, in order.
final class Collected<Element: Sendable>: Sendable {
    private let items = Mutex<[Element]>([])

    var values: [Element] { items.withLock { $0 } }

    func append(_ element: Element) {
        items.withLock { $0.append(element) }
    }
}

/// Polls `condition` until it holds, for at most about three seconds.
func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<600 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

/// The head of an HTTP/1.1 answer.
func responseHead(_ status: Int, _ headers: [String] = []) -> String {
    (["HTTP/1.1 \(status) Status"] + headers).joined(separator: "\r\n") + "\r\n\r\n"
}
