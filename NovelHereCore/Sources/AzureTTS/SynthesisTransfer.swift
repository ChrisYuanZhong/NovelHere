import CoreModel
import Foundation
import ListeningContracts
import Synchronization
import TTSControl

/// One text request from the moment its task exists to its one `finished` event: turns
/// what URLSession reports into `SynthesisEvent`s and, at the end, into the evidence
/// `AttemptClassifier` reads.
///
/// Created by `AzureSpeechClient.synthesize`; called by `SessionEventRouter` on the serial
/// callback queue, which is what keeps the receiver's events in order; `cancel` may come
/// from any thread. It holds the receiver until `finished` was delivered and belongs to no
/// Swift task: only `cancel` stops it.
final class SynthesisTransfer: TaskEvents {
    private struct State {
        var task: URLSessionTask?
        var receiver: (any SynthesisReceiver)?
        var cancelRequested = false
        var challengeRefused = false
        var head: ResponseHead?
        /// The response head had a `Content-Length`, which URLSession holds an HTTP/1.x
        /// body to.
        var hasContentLength = false
        /// The response head had a `Transfer-Encoding` (URLSession shows a chunked HTTP/1.1
        /// body so, with the value rewritten to "Identity" once it has decoded it).
        var isChunked = false
        /// The start of an error answer's body, for `ServerHintParser`.
        var errorBody = Data()
        var bytesReceived = 0
        var transactions: [TransactionFacts] = []
        var responseStartedAt: TimeInterval?
        var firstByteAt: TimeInterval?
    }

    let id: SynthesisRequestID
    private let startedAt: TimeInterval
    private let clock: any TimeSource
    private let onEnd: @Sendable () -> Void
    private let state: Mutex<State>

    /// - Parameter onEnd: called once, when the request is over, before `finished` is
    ///   delivered.
    init(
        request: SynthesisRequest, receiver: any SynthesisReceiver, startedAt: TimeInterval, clock: any TimeSource,
        onEnd: @escaping @Sendable () -> Void
    ) {
        id = request.id
        self.startedAt = startedAt
        self.clock = clock
        self.onEnd = onEnd
        state = Mutex(State(receiver: receiver))
    }

    /// Before the task is resumed.
    func attach(_ task: URLSessionTask) {
        state.withLock { $0.task = task }
    }

    /// `CloudSpeechProvider.setPriority`: the task's priority, a hint.
    func setTaskPriority(_ priority: Float) {
        state.withLock { $0.task }?.priority = priority
    }

    /// `CloudSpeechProvider.cancel`: the request ends with `canceledByUs` set, unless it
    /// was over already.
    func cancel() {
        let task = state.withLock { state in
            state.cancelRequested = true
            return state.task
        }
        task?.cancel()
    }

    // MARK: TaskEvents

    func responseArrived(_ response: HTTPURLResponse) {
        let head = ResponseHeadParser.head(of: response)
        let now = clock.now()
        let receiver: (any SynthesisReceiver)? = state.withLock { state in
            // A second head would be a multipart answer; the first one stands.
            guard state.head == nil else { return nil }
            state.head = head
            state.hasContentLength = response.value(forHTTPHeaderField: "Content-Length") != nil
            state.isChunked = response.value(forHTTPHeaderField: "Transfer-Encoding") != nil
            state.responseStartedAt = now
            return state.receiver
        }
        receiver?.receive(.responseStarted(head))
    }

    func challengeRefused(answer: HTTPURLResponse?) {
        state.withLock { $0.challengeRefused = true }
        if let answer { responseArrived(answer) }
    }

    func dataArrived(_ data: Data) {
        guard !data.isEmpty else { return }
        let now = clock.now()
        let receiver: (any SynthesisReceiver)? = state.withLock { state in
            state.bytesReceived += data.count
            state.firstByteAt = state.firstByteAt ?? now
            guard let head = state.head else { return nil }
            guard (200..<300).contains(head.status) else {
                let room = ServerHintParser.bodyLimit - state.errorBody.count
                if room > 0 { state.errorBody.append(data.prefix(room)) }
                return nil
            }
            // A 2xx answer that is not audio came from something in between: none of it
            // is handed on, and the transfer is left to end by itself.
            return head.isAudio ? state.receiver : nil
        }
        receiver?.receive(.bytes(data))
    }

    func metricsCollected(_ transactions: [TransactionFacts]) {
        state.withLock { $0.transactions = transactions }
    }

    func completed(error: (any Error)?) {
        let finishedAt = clock.now()
        let (receiver, completion): ((any SynthesisReceiver)?, SynthesisCompletion) = state.withLock { state in
            let status = state.head?.status
            let urlErrorCode = TransportFailure.urlErrorCode(
                of: error, challengeRefused: state.challengeRefused, answered: status != nil)
            let isSuccess = status.map { (200..<300).contains($0) } ?? false
            let lastAttempt = TransportEvidence.lastAttempt(state.transactions)
            let completion = SynthesisCompletion(
                report: TransportEvidence.report(
                    transactions: state.transactions, urlErrorCode: urlErrorCode, httpStatus: status,
                    bytesReceived: state.bytesReceived,
                    // A cancel that came after the task was over changed nothing.
                    canceledByUs: state.cancelRequested && urlErrorCode == URLError.Code.cancelled.rawValue),
                hints: status == nil || isSuccess
                    ? .none
                    : ServerHintParser.hints(retryAfterSeconds: state.head?.retryAfterSeconds, body: state.errorBody),
                unavailableReason: TransportFailure.unavailableReason(of: error),
                responseIsNotAudio: isSuccess && state.head?.isAudio == false,
                bodyFraming: status == nil ? nil : TransportEvidence.bodyFraming(
                    protocol: lastAttempt?.networkProtocol, hasContentLength: state.hasContentLength,
                    isChunked: state.isChunked),
                wasResent: TransportEvidence.wasResent(state.transactions),
                reusedConnection: lastAttempt?.reusedConnection ?? false,
                networkProtocol: lastAttempt?.networkProtocol,
                timing: SynthesisTiming(
                    startedAt: startedAt, responseStartedAt: state.responseStartedAt,
                    firstByteAt: state.firstByteAt, finishedAt: finishedAt))
            let receiver = state.receiver
            state.receiver = nil
            state.task = nil
            state.errorBody = Data()
            return (receiver, completion)
        }
        onEnd()
        receiver?.receive(.finished(completion))
    }
}
