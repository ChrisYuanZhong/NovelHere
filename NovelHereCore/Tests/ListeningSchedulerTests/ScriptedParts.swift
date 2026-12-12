import CoreModel
import Foundation
import ListeningContracts
import ListeningScheduler
import Synchronization
import TTSControl

// Scripted stand-ins for the network: a provider that records every request and lets the
// test answer it, a probe that answers by a rule the test sets, a path monitor the test
// reports through. None of them touches the network.

/// A `CloudSpeechProvider` that records requests; the test delivers their events.
final class ScriptedProvider: CloudSpeechProvider {
    struct Sent: Sendable {
        let request: SynthesisRequest
        let receiver: any SynthesisReceiver
        let at: TimeInterval
    }

    private let clock: any TimeSource
    private let sent = Mutex<[Sent]>([])
    private let canceledIDs = Mutex<[SynthesisRequestID]>([])
    private let movedHints = Mutex<[(id: SynthesisRequestID, priority: TransportPriority)]>([])

    init(clock: any TimeSource) {
        self.clock = clock
    }

    func synthesize(_ request: SynthesisRequest, to receiver: any SynthesisReceiver) {
        let now = clock.now()
        sent.withLock { $0.append(Sent(request: request, receiver: receiver, at: now)) }
    }

    func cancel(_ id: SynthesisRequestID) {
        canceledIDs.withLock { $0.append(id) }
    }

    func setPriority(_ priority: TransportPriority, of id: SynthesisRequestID) {
        movedHints.withLock { $0.append((id, priority)) }
    }

    var requests: [Sent] { sent.withLock { $0 } }
    var canceled: [SynthesisRequestID] { canceledIDs.withLock { $0 } }
    /// Every `setPriority`, in order.
    var hintMoves: [(id: SynthesisRequestID, priority: TransportPriority)] { movedHints.withLock { $0 } }

    /// The hint request `index` runs with now: the one it was sent with, or the last it was
    /// moved to.
    func hint(of index: Int) -> TransportPriority {
        let request = requests[index].request
        return hintMoves.last { $0.id == request.id }?.priority ?? request.priority
    }

    /// Delivers events to request `index`, in order.
    func deliver(_ events: [SynthesisEvent], to index: Int) {
        let receiver = sent.withLock { $0[index].receiver }
        for event in events { receiver.receive(event) }
    }
}

/// What a scripted response consists of.
enum Responses {
    static func timing(_ start: TimeInterval, _ end: TimeInterval) -> SynthesisTiming {
        SynthesisTiming(startedAt: start, responseStartedAt: start, firstByteAt: start, finishedAt: end)
    }

    /// A 200 that delivers `audio` in `chunks` pieces and ends without error.
    static func whole(_ audio: Data, chunks: Int = 4, start: TimeInterval = 0, end: TimeInterval = 0.5) -> [SynthesisEvent] {
        [.responseStarted(ResponseHead(status: 200, contentType: "audio/mpeg"))] + bytes(audio, chunks: chunks)
            + [.finished(SynthesisCompletion(
                report: AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: audio.count),
                timing: timing(start, end)))]
    }

    /// A 200 that delivers `audio` and then loses its connection (-1005).
    static func cut(_ audio: Data, start: TimeInterval = 0, end: TimeInterval = 0.5) -> [SynthesisEvent] {
        [.responseStarted(ResponseHead(status: 200, contentType: "audio/mpeg"))] + bytes(audio, chunks: 2)
            + [.finished(SynthesisCompletion(
                report: AttemptReport(
                    urlErrorCode: -1005, requestStarted: true, bodyFullySent: true, httpStatus: 200,
                    bytesReceived: audio.count),
                timing: timing(start, end)))]
    }

    /// A status other than 2xx, with no audio.
    static func status(_ status: Int, retryAfter: TimeInterval? = nil, start: TimeInterval = 0) -> [SynthesisEvent] {
        [.responseStarted(ResponseHead(status: status, retryAfterSeconds: retryAfter)),
         .finished(SynthesisCompletion(
            report: AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: status),
            hints: ServerHints(retryAfter: retryAfter), timing: timing(start, start + 0.1)))]
    }

    /// The body left and nothing came back (a timeout): possibly sent, a loss.
    static func noAnswer(start: TimeInterval = 0, end: TimeInterval = 10) -> [SynthesisEvent] {
        [.finished(SynthesisCompletion(
            report: AttemptReport(urlErrorCode: -1001, requestStarted: true, bodyFullySent: true),
            timing: timing(start, end)))]
    }

    /// Ended before URLSession was asked to send anything.
    static func local(_ failure: LocalRequestFailure, at time: TimeInterval = 0) -> [SynthesisEvent] {
        [.finished(SynthesisCompletion(
            report: AttemptReport(requestStarted: false, bodyFullySent: false), localFailure: failure,
            timing: timing(time, time)))]
    }

    private static func bytes(_ audio: Data, chunks: Int) -> [SynthesisEvent] {
        let size = max(1, (audio.count + chunks - 1) / max(chunks, 1))
        return stride(from: 0, to: audio.count, by: size).map { start in
            .bytes(audio.subdata(in: start..<min(start + size, audio.count)))
        }
    }
}

/// A `ReachabilityProbing` that answers by the rule the test sets.
final class ScriptedProbe: ReachabilityProbing {
    private let clock: any TimeSource
    private let rule: Mutex<@Sendable (ProbeRequest) -> ProbeResult>
    private let calls = Mutex<[Check]>([])

    struct Check: Sendable {
        let request: ProbeRequest
        let at: TimeInterval
        let result: ProbeResult

        var passed: Bool {
            if case .passed = ReachabilityCheck.verdict(for: result.check) { return true }
            return false
        }
    }

    init(clock: any TimeSource, answer: @escaping @Sendable (ProbeRequest) -> ProbeResult = { _ in .passed }) {
        self.clock = clock
        rule = Mutex(answer)
    }

    func answer(with rule: @escaping @Sendable (ProbeRequest) -> ProbeResult) {
        self.rule.withLock { $0 = rule }
    }

    func probe(_ request: ProbeRequest) async -> ProbeResult {
        let now = clock.now()
        let result = rule.withLock { $0 }(request)
        calls.withLock { $0.append(Check(request: request, at: now, result: result)) }
        return result
    }

    var checks: [Check] { calls.withLock { $0 } }
}

extension ProbeResult {
    /// The keyless check's expected answer: 401, empty body, about 0.1 s.
    static let passed = ProbeResult.answered(status: 401, roundTripSeconds: 0.1)
    static let timedOut = ProbeResult.failed(urlErrorCode: -1001)
    static let noPath = ProbeResult.failed(urlErrorCode: -1009)
}

/// A `NetworkPathMonitoring` the test reports through. Like `NWPathMonitor`, a new monitor
/// reports the current path first.
final class ScriptedPathMonitor: NetworkPathMonitoring {
    private struct State {
        var current: NetworkPathReport?
        var latest: AsyncStream<NetworkPathReport>.Continuation?
        var created = 0
    }

    private let state = Mutex(State())

    init(_ initial: NetworkPathReport? = nil) {
        state.withLock { $0.current = initial }
    }

    func reports() -> AsyncStream<NetworkPathReport> {
        let (stream, continuation) = AsyncStream.makeStream(of: NetworkPathReport.self)
        state.withLock { state in
            state.latest?.finish()
            state.latest = continuation
            state.created += 1
            if let current = state.current { continuation.yield(current) }
        }
        return stream
    }

    func report(_ report: NetworkPathReport) {
        state.withLock { state in
            state.current = report
            state.latest?.yield(report)
        }
    }

    var monitorsCreated: Int { state.withLock { $0.created } }
    var hasCurrent: Bool { state.withLock { $0.current != nil } }
    var currentPath: NetworkPath? { state.withLock { $0.current?.path } }
}

extension NetworkPathReport {
    static let wifi = NetworkPathReport(path: .available(NetworkIdentity(
        primary: NetworkInterface(kind: .wifi, name: "en0"), networkToken: "home")))
    static let cellular = NetworkPathReport(
        path: .available(NetworkIdentity(primary: NetworkInterface(kind: .cellular, name: "pdp_ip0"))), isExpensive: true)
    static let noPath = NetworkPathReport(path: .none)
}

/// Records `markSucceeded`.
final class SuccessRecorder: ConfigSuccessRecording {
    private let ids = Mutex<[String]>([])

    func markSucceeded(configID: String) async {
        ids.withLock { $0.append(configID) }
    }

    var recorded: [String] { ids.withLock { $0 } }
}
