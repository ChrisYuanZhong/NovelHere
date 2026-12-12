import Foundation
import ListeningContracts
import Synchronization

/// One reachability check from its task to its `ProbeResult` (PLAN 6.7 rule 2).
///
/// Created by `AzureSpeechClient.probe`, which awaits `result`; called by
/// `SessionEventRouter` on the callback queue, by the deadline timer and by the
/// cancellation handler of the calling task. Whatever happens, the continuation is resumed
/// exactly once.
final class ProbeTransfer: TaskEvents {
    private struct State {
        var task: URLSessionTask?
        var continuation: CheckedContinuation<ProbeResult, Never>?
        var isOver = false
        var canceledByCaller = false
        var deadlinePassed = false
        var challengeRefused = false
        var status: Int?
        var transactions: [TransactionFacts] = []
    }

    private let state = Mutex(State())

    /// Runs `task` and returns what the check came back with, no later than
    /// `deadlineSeconds` after the task was resumed.
    func result(of task: URLSessionTask, deadlineSeconds: TimeInterval) async -> ProbeResult {
        await withCheckedContinuation { continuation in
            let canceledEarly = state.withLock { state in
                state.task = task
                state.continuation = continuation
                return state.canceledByCaller
            }
            // Resumed in every case: a task that is never resumed stays with its session
            // for good and would keep a retired session from ever being invalidated.
            task.resume()
            if canceledEarly { task.cancel() }
            DispatchQueue.global().asyncAfter(deadline: .now() + deadlineSeconds) { [self] in deadlineReached() }
        }
    }

    /// The calling task was canceled: the check ends as `failed` with -999.
    func cancelByCaller() {
        let task = state.withLock { state in
            state.canceledByCaller = true
            return state.task
        }
        task?.cancel()
    }

    /// The one time limit of a check. The session is left alone.
    private func deadlineReached() {
        let task: URLSessionTask? = state.withLock { state in
            guard !state.isOver else { return nil }
            state.deadlinePassed = true
            return state.task
        }
        task?.cancel()
    }

    // MARK: TaskEvents

    func responseArrived(_ response: HTTPURLResponse) {
        state.withLock { $0.status = $0.status ?? response.statusCode }
    }

    /// An answer that demands credentials is an answer: the host was reached.
    func challengeRefused(answer: HTTPURLResponse?) {
        state.withLock { $0.challengeRefused = true }
        if let answer { responseArrived(answer) }
    }

    /// The body of a check's answer is of no interest.
    func dataArrived(_ data: Data) {}

    func metricsCollected(_ transactions: [TransactionFacts]) {
        state.withLock { $0.transactions = transactions }
    }

    func completed(error: (any Error)?) {
        let (continuation, result): (CheckedContinuation<ProbeResult, Never>?, ProbeResult) = state.withLock { state in
            state.isOver = true
            state.task = nil
            let continuation = state.continuation
            state.continuation = nil
            return (continuation, Self.result(of: state, error: error))
        }
        continuation?.resume(returning: result)
    }

    private static func result(of state: State, error: (any Error)?) -> ProbeResult {
        if state.canceledByCaller { return .failed(urlErrorCode: URLError.Code.cancelled.rawValue) }
        if let status = state.status {
            // Any HTTP answer is an answer, also one whose body was cut afterward, by the
            // deadline too: the check passes on the status (PLAN 6.7 rule 2), and the body
            // is of no interest.
            return .answered(status: status, roundTripSeconds: TransportEvidence.roundTripSeconds(state.transactions) ?? 0)
        }
        if state.deadlinePassed { return .failed(urlErrorCode: URLError.Code.timedOut.rawValue) }
        let code = TransportFailure.urlErrorCode(of: error, challengeRefused: state.challengeRefused, answered: false)
        return .failed(
            urlErrorCode: code ?? URLError.Code.unknown.rawValue,
            unavailableReason: TransportFailure.unavailableReason(of: error))
    }
}
