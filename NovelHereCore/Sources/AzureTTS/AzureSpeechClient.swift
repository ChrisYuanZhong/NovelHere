import CoreModel
import Foundation
import ListeningContracts
import Synchronization
import TTSControl

/// The cloud voice on URLSession (PLAN 5.3, 6.7): sends one piece of text and hands the
/// audio on while it arrives, and runs the keyless reachability check on the same
/// connection pool.
///
/// Created once by the app and handed to `Listening`'s scheduler as its
/// `CloudSpeechProvider` and `ReachabilityProbing`. Every invariant of those two protocols
/// holds here; the ones that shape the code:
/// - A request is never retried, redirected, resumed, answered from a cache or tied to a
///   Swift task. Only `cancel` and the request's idle timeout end one: there is no total
///   timeout.
/// - Whether a running request may be canceled after a change of network (PLAN 6.7 rule
///   5) is not decided here and needs nothing from here but the events: the gate knows the
///   interface each request started on and, from the caller's `noteBytesReceived`, when it
///   last delivered (`CloudGate.cancellationAdvice`).
/// - The key is read from the `SecretStore` when a request is sent and exists only in that
///   request's header. No event, result or description of this module carries it.
/// - In a DEBUG build every keyed request is first admitted by the spend guard
///   (`AzureSpendGuard`, the installed one unless the client was given its own); a refused
///   one ends as `LocalRequestFailure.spendGuard` and is never built.
/// - The evidence of a finished request comes from the task's metrics through
///   `TransportEvidence`, never from the error code alone.
public final class AzureSpeechClient: CloudSpeechProvider, ReachabilityProbing {
    private let secrets: any SecretStore
    private let clock: any TimeSource
    private let endpoint: EndpointOverride?
    private let ownBudget: (any RequestBudget)?
    private let sessions: SessionRegistry
    private let running = RunningTransfers()

    /// - Parameters:
    ///   - secrets: where the subscription keys are (the Keychain in the app).
    ///   - clock: the clock the gate is driven with; `SynthesisTiming` is on it.
    public convenience init(secrets: any SecretStore, clock: any TimeSource) {
        self.init(secrets: secrets, clock: clock, endpoint: nil, metricsObserver: nil)
    }

    /// For this package's tests.
    /// - Parameters:
    ///   - endpoint: sends every request to a loopback server instead (`EndpointOverride`).
    ///   - metricsObserver: gets the metrics of every finished task, text or check.
    ///   - budget: the spend guard to ask instead of the installed one.
    init(
        secrets: any SecretStore, clock: any TimeSource, endpoint: EndpointOverride?,
        metricsObserver: (@Sendable (URLSessionTaskMetrics) -> Void)?, budget: (any RequestBudget)? = nil
    ) {
        self.secrets = secrets
        self.clock = clock
        self.endpoint = endpoint
        ownBudget = budget
        sessions = SessionRegistry(metricsObserver: metricsObserver)
    }

    /// Asked at send time, so a guard installed after the client was made still applies.
    private var budget: (any RequestBudget)? { ownBudget ?? RequestFactory.installedBudget() }

    // MARK: CloudSpeechProvider

    public func synthesize(_ request: SynthesisRequest, to receiver: any SynthesisReceiver) {
        let startedAt = clock.now()
        let urlRequest: URLRequest
        switch RequestFactory.text(request, secrets: secrets, endpoint: endpoint, budget: budget) {
        case .ready(let built): urlRequest = built
        case .failed(let failure): return finish(failure, startedAt: startedAt, receiver: receiver)
        }
        let transfer = SynthesisTransfer(
            request: request, receiver: receiver, startedAt: startedAt, clock: clock,
            onEnd: { [running] in running.remove(request.id) })
        guard let task = sessions.makeTask(with: urlRequest, on: request.session, events: transfer) else {
            return finish(.sessionRetired, startedAt: startedAt, receiver: receiver)
        }
        transfer.attach(task)
        running.add(transfer)
        task.priority = Self.taskPriority(request.priority)
        task.resume()
    }

    /// `TransportPriority` as URLSession takes it: a hint, set before the task starts and
    /// changed while it runs (`setPriority`), which URLSession allows at any time (a
    /// protocol may ignore a change once the task has started).
    static func taskPriority(_ priority: TransportPriority) -> Float {
        switch priority {
        case .awaited: URLSessionTask.highPriority
        case .ahead: URLSessionTask.defaultPriority
        case .background: URLSessionTask.lowPriority
        }
    }

    public func cancel(_ id: SynthesisRequestID) {
        running.transfer(id)?.cancel()
    }

    public func setPriority(_ priority: TransportPriority, of id: SynthesisRequestID) {
        running.transfer(id)?.setTaskPriority(Self.taskPriority(priority))
    }

    /// A request that ends before URLSession is asked for anything. The event is delivered
    /// like every other one: on the callback queue, after `synthesize` has returned.
    private func finish(_ failure: LocalRequestFailure, startedAt: TimeInterval, receiver: any SynthesisReceiver) {
        let clock = clock
        sessions.callbackQueue.addOperation {
            let report = TransportEvidence.report(
                transactions: [], urlErrorCode: nil, httpStatus: nil, bytesReceived: 0, canceledByUs: false)
            receiver.receive(.finished(SynthesisCompletion(
                report: report, localFailure: failure,
                timing: SynthesisTiming(startedAt: startedAt, finishedAt: clock.now()))))
        }
    }

    // MARK: ReachabilityProbing

    public func probe(_ request: ProbeRequest) async -> ProbeResult {
        guard let urlRequest = RequestFactory.check(
            host: request.session.host, timeoutSeconds: request.deadlineSeconds, endpoint: endpoint, budget: budget)
        else { return .failed(urlErrorCode: URLError.Code.badURL.rawValue) }
        let transfer = ProbeTransfer()
        return await withTaskCancellationHandler {
            guard !Task.isCancelled,
                  let task = sessions.makeTask(with: urlRequest, on: request.session, events: transfer)
            else { return .failed(urlErrorCode: URLError.Code.cancelled.rawValue) }
            return await transfer.result(of: task, deadlineSeconds: request.deadlineSeconds)
        } onCancel: {
            transfer.cancelByCaller()
        }
    }
}

/// The transfers in flight by request id, for `cancel`. A transfer takes itself out when
/// it is over.
private final class RunningTransfers: Sendable {
    private let transfers = Mutex<[SynthesisRequestID: SynthesisTransfer]>([:])

    func add(_ transfer: SynthesisTransfer) {
        transfers.withLock { $0[transfer.id] = transfer }
    }

    func remove(_ id: SynthesisRequestID) {
        transfers.withLock { $0[id] = nil }
    }

    func transfer(_ id: SynthesisRequestID) -> SynthesisTransfer? {
        transfers.withLock { $0[id] }
    }
}
