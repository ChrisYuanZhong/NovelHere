import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import TTSConfig
import TTSControl

// The only fakes on the network side of the facade: a cloud voice and its check that answer
// with real Azure audio on the test's clock, and a path monitor the test reports through.
// Nothing here touches the network.

/// A `CloudSpeechProvider` and `ReachabilityProbing` that records every request and check.
/// A request is answered by `deliverDue()` once the listening clock has passed its latency
/// (PLAN 6: 0.5 s + 10 ms per character), with the fixture's Azure answer repeated to about
/// the text's length, unless the test holds it.
final class ScriptedCloud: CloudSpeechProvider, ReachabilityProbing {
    struct Sent: Sendable {
        let request: SynthesisRequest
        let receiver: any SynthesisReceiver
        let at: TimeInterval
        /// Counted characters (`BillableCounter`), as the ledger reserves them.
        let counted: Int
        var answered = false
        /// Bytes `deliverPart` delivered.
        var delivered = 0
        /// When `deliverPart` delivered the first of them.
        var firstPartAt: TimeInterval?
    }

    struct Check: Sendable {
        let at: TimeInterval
        let passed: Bool
    }

    private struct State {
        var sent: [Sent] = []
        var checks: [Check] = []
        var canceled: [SynthesisRequestID] = []
        var hintMoves: [(id: SynthesisRequestID, priority: TransportPriority)] = []
        var checksPass = true
        var holdsAnswers = false
        var answersAsLongAsTheirText = false
        /// With `answerWithTruth`: the book's spoken sentences, and the answers made so far.
        var truthBook: [TruthAudio.Spoken]?
        var truths: [SynthesisRequestID: (serverRate: String?, audio: Data, sentences: [TruthAudio.Sentence])] = [:]
        var truthMisses: [String] = []
    }

    private let clock: any TimeSource
    private let state = Mutex(State())

    init(clock: any TimeSource) {
        self.clock = clock
    }

    // MARK: CloudSpeechProvider, ReachabilityProbing

    func synthesize(_ request: SynthesisRequest, to receiver: any SynthesisReceiver) {
        let sent = Sent(
            request: request, receiver: receiver, at: clock.now(),
            counted: BillableCounter.count(text: request.text, config: request.config))
        state.withLock { $0.sent.append(sent) }
    }

    func cancel(_ id: SynthesisRequestID) {
        state.withLock { $0.canceled.append(id) }
    }

    func setPriority(_ priority: TransportPriority, of id: SynthesisRequestID) {
        state.withLock { $0.hintMoves.append((id, priority)) }
    }

    func probe(_ request: ProbeRequest) async -> ProbeResult {
        let now = clock.now()
        let passes = state.withLock { state in
            state.checks.append(Check(at: now, passed: state.checksPass))
            return state.checksPass
        }
        return passes ? .answered(status: 401, roundTripSeconds: 0.1) : .failed(urlErrorCode: -1001)
    }

    // MARK: Script

    var requests: [Sent] { state.withLock { $0.sent } }
    var checks: [Check] { state.withLock { $0.checks } }
    var canceled: [SynthesisRequestID] { state.withLock { $0.canceled } }

    /// The hint request `index` runs with now: the one it was sent with, or the last
    /// `setPriority` moved it to.
    func hint(of index: Int) -> TransportPriority {
        let request = requests[index].request
        return state.withLock { $0.hintMoves.last { $0.id == request.id } }?.priority ?? request.priority
    }

    /// Checks time out (the link is gone although the path says otherwise) or pass again.
    func setChecksPass(_ passes: Bool) {
        state.withLock { $0.checksPass = passes }
    }

    /// Requests sent from now on stay unanswered until `release`.
    func holdAnswers(_ holds: Bool) {
        state.withLock { $0.holdsAnswers = holds }
    }

    /// Answers as long as their text takes (`AzureAudio.answer(forCharacters:exact:)`), not
    /// whole copies of the 16 s fixture: a short piece (a chapter title) is a short answer.
    func answerAsLongAsTheText(_ exact: Bool) {
        state.withLock { $0.answersAsLongAsTheirText = exact }
    }

    /// Answers whose sentences lie where the test knows them (`TruthAudio`), for the
    /// sentences of `book` (its spoken sentences in order, with their texts), at the speed
    /// the request names. Ahead of `answerAsLongAsTheText`.
    func answerWithTruth(_ book: [TruthAudio.Spoken]) {
        state.withLock { $0.truthBook = book }
    }

    /// Request texts `answerWithTruth` could not find in its book (answered as long as
    /// their text instead).
    var truthMisses: [String] { state.withLock { $0.truthMisses } }

    /// Where the sentences lie in the answer to the piece of `entryCount` sentences whose
    /// entry `entry` is `position`, at `serverRate`: the truth of every answer made for it
    /// (the same sentences at the same speed sound the same); nil when none was.
    func truth(entryCount: Int, entry: Int, is position: SentencePosition, serverRate: String?) -> [TruthAudio.Sentence]? {
        state.withLock { state in
            state.truths.values.first {
                $0.serverRate == serverRate && $0.sentences.count == entryCount
                    && $0.sentences.indices.contains(entry) && $0.sentences[entry].position == position
            }?.sentences
        }
    }

    private func truthAnswer(for sent: Sent) -> Data? {
        let (book, made) = state.withLock { ($0.truthBook, $0.truths[sent.request.id]) }
        guard let book else { return nil }
        if let made { return made.audio }
        guard let sentences = TruthAudio.sentences(of: sent.request.text, in: book) else {
            state.withLock { $0.truthMisses.append(sent.request.text) }
            return nil
        }
        let rate = sent.request.config.serverRate
        let answer = TruthAudio.answer(sentences, speed: rate.flatMap(Double.init) ?? 1)
        state.withLock { $0.truths[sent.request.id] = (rate, answer.audio, answer.sentences) }
        return answer.audio
    }

    /// Seconds of audio in request `index`'s answer (6,000 bytes a second).
    func answerSeconds(of index: Int) -> TimeInterval {
        Double(audio(for: requests[index]).count) / 6_000
    }

    /// With `answerAsLongAsTheText`, at the speed the request names: the voice makes the
    /// speed (design-2 §1.7), so 0.2 s per character ÷ the speed.
    private func audio(for sent: Sent) -> Data {
        if let truth = truthAnswer(for: sent) { return truth }
        let exact = state.withLock { $0.answersAsLongAsTheirText }
        let speed = exact ? sent.request.config.serverRate.flatMap(Double.init) ?? 1 : 1
        return AzureAudio.answer(forCharacters: sent.request.text.count, exact: exact, speed: speed)
    }

    /// Answers every request whose latency has passed on the clock. True when it answered any.
    @discardableResult
    func deliverDue() -> Bool {
        let now = clock.now()
        let due = state.withLock { state -> [Sent] in
            guard !state.holdsAnswers else { return [] }
            var due: [Sent] = []
            for index in state.sent.indices where !state.sent[index].answered {
                let sent = state.sent[index]
                guard sent.at + Self.latency(characters: sent.request.text.count) <= now + 1e-9 else { continue }
                state.sent[index].answered = true
                due.append(sent)
            }
            return due
        }
        for sent in due {
            for event in Self.wholeAnswer(to: sent, audio: audio(for: sent)) { sent.receiver.receive(event) }
        }
        return !due.isEmpty
    }

    /// Delivers request `index`'s whole answer now, held or not.
    func deliverWhole(of index: Int) {
        let sent = state.withLock { state -> Sent in
            state.sent[index].answered = true
            return state.sent[index]
        }
        for event in Self.wholeAnswer(to: sent, audio: audio(for: sent)) { sent.receiver.receive(event) }
    }

    /// Delivers request `index`'s answer up to `share` of it and then nothing: the process
    /// is killed with the response arriving, more arrives (a later call with a larger
    /// share), or the transfer breaks (`breakTransfer`).
    func deliverPart(of index: Int, share: Double) {
        let audio = audio(for: requests[index])
        let end = Int(Double(audio.count) * share)
        let now = clock.now()
        let (sent, start) = state.withLock { state -> (Sent, Int?) in
            let wasAnswered = state.sent[index].answered
            let start = state.sent[index].delivered
            state.sent[index].answered = true
            state.sent[index].delivered = max(start, end)
            if state.sent[index].firstPartAt == nil { state.sent[index].firstPartAt = now }
            return (state.sent[index], wasAnswered ? start : nil)
        }
        if start == nil { sent.receiver.receive(.responseStarted(ResponseHead(status: 200, contentType: "audio/mpeg"))) }
        let from = start ?? 0
        if end > from { sent.receiver.receive(.bytes(audio.subdata(in: from..<end))) }
    }

    /// Request `index`'s connection is lost after what `deliverPart` delivered (-1005 after
    /// a 200): a broken transfer (decision 81).
    func breakTransfer(of index: Int) {
        let sent = requests[index]
        let now = clock.now()
        let first = sent.firstPartAt ?? sent.at
        sent.receiver.receive(.finished(SynthesisCompletion(
            report: AttemptReport(
                urlErrorCode: -1005, requestStarted: true, bodyFullySent: true, httpStatus: 200,
                bytesReceived: sent.delivered),
            timing: SynthesisTiming(startedAt: sent.at, responseStartedAt: first, firstByteAt: first, finishedAt: now))))
    }

    /// Request `index`'s transfer ends without an error after what `deliverPart` delivered:
    /// a whole answer once that was all of it (decision 81).
    func endTransfer(of index: Int) {
        let sent = requests[index]
        let now = clock.now()
        let first = sent.firstPartAt ?? sent.at
        sent.receiver.receive(.finished(SynthesisCompletion(
            report: AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: sent.delivered),
            timing: SynthesisTiming(startedAt: sent.at, responseStartedAt: first, firstByteAt: first, finishedAt: now))))
    }

    /// Request `index` is refused: a status other than 2xx, with no audio.
    func refuse(_ index: Int, status: Int) {
        let now = clock.now()
        let sent = state.withLock { state -> Sent in
            state.sent[index].answered = true
            return state.sent[index]
        }
        sent.receiver.receive(.responseStarted(ResponseHead(status: status)))
        sent.receiver.receive(.finished(SynthesisCompletion(
            report: AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: status),
            timing: SynthesisTiming(startedAt: sent.at, responseStartedAt: now, finishedAt: now))))
    }

    static func latency(characters: Int) -> TimeInterval {
        0.5 + 0.01 * Double(characters)
    }

    private static func wholeAnswer(to sent: Sent, audio: Data) -> [SynthesisEvent] {
        let end = sent.at + latency(characters: sent.request.text.count)
        let size = max(1, audio.count / 3)
        let chunks = stride(from: 0, to: audio.count, by: size).map {
            SynthesisEvent.bytes(audio.subdata(in: $0..<min($0 + size, audio.count)))
        }
        return [.responseStarted(ResponseHead(status: 200, contentType: "audio/mpeg"))] + chunks + [
            .finished(SynthesisCompletion(
                report: AttemptReport(
                    requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: audio.count),
                timing: SynthesisTiming(startedAt: sent.at, responseStartedAt: sent.at, firstByteAt: sent.at, finishedAt: end))),
        ]
    }
}

/// The fixture's real Azure answer (80 characters of Lu Xun's 故乡, public domain).
enum AzureAudio {
    static let directory = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
    static let mp3 = try! Data(contentsOf: directory.appendingPathComponent("A_80_run1.mp3"))
    /// What it says.
    static let text = try! String(contentsOf: directory.appendingPathComponent("A_80_run1.txt"), encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    /// 674 frames of 24 ms.
    static let seconds = 16.176

    /// The answer repeated to about the length `characters` take at 0.2 s each. Every copy
    /// ends in Azure's trailing silence, so the result decodes and is judged as one whole
    /// longer answer. Whole copies, at least one (16 s); with `exact`, cut at a 24 ms frame
    /// of 144 bytes to the length itself (as `ListeningSimulation.answersOfExactLength`).
    static func answer(forCharacters characters: Int, exact: Bool = false, speed: Double = 1) -> Data {
        let length = Double(characters) * 0.2 / (speed.isFinite && speed > 0 ? speed : 1)
        let copies = max(1, Int((length / seconds).rounded(exact ? .up : .toNearestOrAwayFromZero)))
        var data = Data()
        for _ in 0..<copies { data.append(mp3) }
        guard exact else { return data }
        return data.prefix(max(1, Int((length / 0.024).rounded())) * 144)
    }
}

/// A `NetworkPathMonitoring` the test reports through. Like `NWPathMonitor`, a new monitor
/// reports the current path first.
final class ScriptedPathMonitor: NetworkPathMonitoring {
    private struct State {
        var current: NetworkPathReport?
        var latest: AsyncStream<NetworkPathReport>.Continuation?
    }

    private let state = Mutex(State())

    init(_ initial: NetworkPathReport?) {
        state.withLock { $0.current = initial }
    }

    func reports() -> AsyncStream<NetworkPathReport> {
        let (stream, continuation) = AsyncStream.makeStream(of: NetworkPathReport.self)
        state.withLock { state in
            state.latest?.finish()
            state.latest = continuation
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

    var current: NetworkPathReport? { state.withLock { $0.current } }
}

extension NetworkPathReport {
    static let wifi = NetworkPathReport(path: .available(NetworkIdentity(
        primary: NetworkInterface(kind: .wifi, name: "en0"), networkToken: "home")))
    static let noPath = NetworkPathReport(path: .none)
}
