import CoreModel
import Foundation
import ListeningContracts
import Synchronization
import TTSConfig
import TTSControl

/// How one call of `AzureOneOffClient` ended: what the facade maps to a message
/// (design-2 §7.2's table) and settles the limiter slot and the usage reservation with.
/// It carries nothing of the key, and a body only for a 2xx answer.
public struct OneOffResponse: Sendable, Equatable {
    /// The row of PLAN 6.7 "What an attempt costs" the call falls in. `.neverSent`:
    /// nothing left the device, so the limiter slot and any usage reservation are given
    /// back. A sample that ended `.complete` was billed in full.
    public var outcome: AttemptOutcome
    /// The HTTP status, when an answer arrived.
    public var status: Int?
    /// `URLError.Code.rawValue` when the task failed; nil when it ended without error.
    public var urlErrorCode: Int?
    /// Set when nothing was handed to URLSession: no key stored, the store locked, nothing
    /// to say, a host that is not a speech host, or the DEBUG spend guard's refusal.
    public var localFailure: LocalRequestFailure?
    /// Why iOS refused the request, when it says so.
    public var unavailableReason: NetworkUnavailableReason?
    /// `Content-Type` of the answer, lowercased, without parameters.
    public var contentType: String?
    /// `Retry-After` of the answer, in seconds.
    public var retryAfterSeconds: TimeInterval?
    /// The body of a 2xx answer (the voice list's JSON, the sample's audio); empty for any
    /// other answer, and for a body larger than `AzureOneOffClient.bodyLimit`.
    public var body: Data
    /// The start of an error answer's body (at most `AzureOneOffClient.errorBodyLimit`
    /// bytes): what an OpenAI-compatible server says went wrong ("Unknown voice…", decision
    /// 96). Empty for a 2xx answer.
    public var errorBody: Data
    /// The body was larger than `AzureOneOffClient.bodyLimit`; the task was canceled.
    public var bodyTooLarge: Bool
    /// The calling task was canceled (the setup's Cancel).
    public var canceledByCaller: Bool
    /// From sending to the end, in seconds.
    public var seconds: TimeInterval

    public init(
        outcome: AttemptOutcome, status: Int? = nil, urlErrorCode: Int? = nil, localFailure: LocalRequestFailure? = nil,
        unavailableReason: NetworkUnavailableReason? = nil, contentType: String? = nil,
        retryAfterSeconds: TimeInterval? = nil, body: Data = Data(), errorBody: Data = Data(), bodyTooLarge: Bool = false,
        canceledByCaller: Bool = false, seconds: TimeInterval = 0
    ) {
        self.errorBody = errorBody
        self.outcome = outcome
        self.status = status
        self.urlErrorCode = urlErrorCode
        self.localFailure = localFailure
        self.unavailableReason = unavailableReason
        self.contentType = contentType
        self.retryAfterSeconds = retryAfterSeconds
        self.body = body
        self.bodyTooLarge = bodyTooLarge
        self.canceledByCaller = canceledByCaller
        self.seconds = seconds
    }

    /// Something may have reached the server: the limiter slot stays used.
    public var mayHaveBeenSent: Bool {
        if case .neverSent = outcome { false } else { true }
    }

    /// A 2xx answer arrived whole.
    public var isSuccess: Bool { outcome == .complete }
}

/// The voice list of a region: the answer, and the voices when it was a 2xx answer that
/// decoded (`AzureVoiceInfo.decodeList`).
public struct OneOffVoiceList: Sendable, Equatable {
    public var response: OneOffResponse
    /// Nil for any other answer, and for a 2xx body that is not a voice list.
    public var voices: [AzureVoiceInfo]?
}

/// The calls of the setup and the voice editor that are not synthesis for playback
/// (design-2 §7.4): the region's voice list with the key, a sample of a voice, and the
/// keyless check that tells an unknown region from a network problem.
///
/// Every request is built by `RequestFactory`, so the DEBUG spend guard admits each keyed
/// one, and the key is read from the `SecretStore` at send time and exists only in the
/// request's header. What comes before (consent, the stub, the key's limiter slot, the
/// usage reservation) and after (settling them, the message) is the facade's one path,
/// `oneOffCloudCall`.
///
/// The requests go on one ephemeral URLSession of the client's own: no cache, no cookies,
/// no stored credentials, redirects and authentication challenges refused, nothing sent on
/// a satellite path, an idle timeout of 15 s and 60 s in all. Unlike synthesis, a call
/// belongs to the task that awaits it: canceling that task cancels the request.
public final class AzureOneOffClient: Sendable {
    /// The idle timeout of each request.
    public static let timeoutSeconds: TimeInterval = 15
    /// The longest a call may take in all.
    public static let totalTimeoutSeconds: TimeInterval = 60
    /// The largest body kept (the voice list of a region is about 0.9 MB).
    public static let bodyLimit = 8 * 1_024 * 1_024
    /// The most of an error answer's body kept.
    public static let errorBodyLimit = 4_096

    private let secrets: any SecretStore
    private let endpoint: EndpointOverride?
    private let ownBudget: (any RequestBudget)?
    private let timeoutSeconds: TimeInterval
    private let session: URLSession
    private let router: SessionEventRouter

    /// - Parameter secrets: where the keys are: the Keychain, with the setup's unsaved key
    ///   laid over it for the length of one call (the facade's `TransientSecretStore`).
    public convenience init(secrets: any SecretStore) {
        self.init(secrets: secrets, endpoint: nil, budget: nil)
    }

    /// For this package's tests.
    /// - Parameters:
    ///   - endpoint: sends every request to a loopback server instead (`EndpointOverride`).
    ///   - budget: the spend guard to ask instead of the installed one.
    init(
        secrets: any SecretStore, endpoint: EndpointOverride?, budget: (any RequestBudget)?,
        timeoutSeconds: TimeInterval = AzureOneOffClient.timeoutSeconds,
        totalTimeoutSeconds: TimeInterval = AzureOneOffClient.totalTimeoutSeconds
    ) {
        self.secrets = secrets
        self.endpoint = endpoint
        ownBudget = budget
        self.timeoutSeconds = timeoutSeconds
        let configuration = SpeechSessionConfiguration.make()
        configuration.timeoutIntervalForRequest = timeoutSeconds
        configuration.timeoutIntervalForResource = totalTimeoutSeconds
        let queue = OperationQueue()
        queue.name = "NovelHere.AzureTTS.oneOff"
        queue.maxConcurrentOperationCount = 1
        router = SessionEventRouter(metricsObserver: nil)
        session = URLSession(configuration: configuration, delegate: router, delegateQueue: queue)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    private var budget: (any RequestBudget)? { ownBudget ?? RequestFactory.installedBudget() }

    // MARK: Calls

    /// GET `https://<host>/cognitiveservices/voices/list` with the key of `secret`. Bills
    /// no characters; a keyed request all the same (the spend guard counts it). The JSON is
    /// decoded here, off the caller's actor.
    public func voiceList(host: String, secret: SecretReference) async -> OneOffVoiceList {
        let response = await send(
            RequestFactory.voiceList(
                host: host, secret: secret, secrets: secrets, timeoutSeconds: timeoutSeconds, endpoint: endpoint,
                budget: budget))
        let voices = response.isSuccess ? try? AzureVoiceInfo.decodeList(response.body) : nil
        return OneOffVoiceList(response: response, voices: voices)
    }

    /// One sample of `config`'s voice (design-2 §7.5): a text request built exactly as a
    /// piece of a book is, with the key of `secret`. Its body is the audio of a 2xx answer;
    /// whether it is audible MP3 is the caller's to decide (`AudioCodec`).
    public func sample(text: String, config: AzureVoiceConfig, secret: SecretReference) async -> OneOffResponse {
        await sample(text: text, config: .azure(config), secret: secret)
    }

    /// A sample of either provider's voice. An OpenAI-compatible server that makes the
    /// whole answer before sending it may take longer than the idle timeout: the voice's
    /// own wait applies, within the call's total.
    public func sample(text: String, config: CloudVoiceConfig, secret: SecretReference) async -> OneOffResponse {
        await send(
            RequestFactory.sample(
                text: text, config: config, secret: secret, secrets: secrets,
                timeoutSeconds: max(timeoutSeconds, config.openAICompatible == nil ? 0 : config.idleTimeoutSeconds),
                endpoint: endpoint, budget: budget))
    }

    /// GET of an OpenAI-compatible server's list (`/models`, `/audio/voices`; decision
    /// 96), with the key of `secret` when `usesKey`. Bills nothing. Its body is the 2xx
    /// answer's JSON; the caller reads it (`OpenAICompatibleLists`).
    public func openAICompatibleList(url: URL, usesKey: Bool, secret: SecretReference) async -> OneOffResponse {
        await send(
            RequestFactory.openAICompatibleList(
                url: url, usesKey: usesKey, secret: secret, secrets: secrets, timeoutSeconds: timeoutSeconds,
                endpoint: endpoint))
    }

    /// The keyless GET of `host`'s voice list: no key, nothing billed. Any answer (the
    /// expected one is 401) means the host exists and was reached. The setup uses it on a
    /// known region (`eastus`) after a free-text region did not resolve.
    public func regionCheck(host: String) async -> OneOffResponse {
        guard let request = RequestFactory.check(
            host: HostKey(host), timeoutSeconds: timeoutSeconds, endpoint: endpoint, budget: budget)
        else { return OneOffResponse(outcome: .neverSent(.policy), localFailure: .configUnusable) }
        return await send(.ready(request))
    }

    // MARK: Sending

    private func send(_ built: RequestFactory.Text) async -> OneOffResponse {
        let request: URLRequest
        switch built {
        case .ready(let ready): request = ready
        case .failed(let failure):
            return OneOffResponse(outcome: .neverSent(failure.neverSentCause), localFailure: failure)
        }
        let transfer = OneOffTransfer()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                transfer.start(request: request, on: session, router: router, continuation: continuation)
            }
        } onCancel: {
            transfer.cancelByCaller()
        }
    }
}

/// One call of `AzureOneOffClient` from its task to its `OneOffResponse`. Called by
/// `SessionEventRouter` on the client's serial queue and by the cancellation handler of the
/// calling task; the continuation is resumed exactly once.
private final class OneOffTransfer: TaskEvents {
    private struct State {
        var task: URLSessionTask?
        var continuation: CheckedContinuation<OneOffResponse, Never>?
        var startedAt = Date()
        var canceledByCaller = false
        var bodyTooLarge = false
        var challengeRefused = false
        var head: ResponseHead?
        var body = Data()
        var errorBody = Data()
        var bytesReceived = 0
        var transactions: [TransactionFacts] = []
    }

    private let state = Mutex(State())

    func start(
        request: URLRequest, on session: URLSession, router: SessionEventRouter,
        continuation: CheckedContinuation<OneOffResponse, Never>
    ) {
        let task = session.dataTask(with: request)
        router.register(self, for: task)
        let canceledEarly = state.withLock { state in
            state.task = task
            state.continuation = continuation
            state.startedAt = Date()
            return state.canceledByCaller
        }
        task.resume()
        if canceledEarly { task.cancel() }
    }

    func cancelByCaller() {
        let task = state.withLock { state in
            state.canceledByCaller = true
            return state.task
        }
        task?.cancel()
    }

    // MARK: TaskEvents

    func responseArrived(_ response: HTTPURLResponse) {
        let head = ResponseHeadParser.head(of: response)
        state.withLock { $0.head = $0.head ?? head }
    }

    func challengeRefused(answer: HTTPURLResponse?) {
        state.withLock { $0.challengeRefused = true }
        if let answer { responseArrived(answer) }
    }

    func dataArrived(_ data: Data) {
        let tooLarge: URLSessionTask? = state.withLock { state in
            state.bytesReceived += data.count
            if let status = state.head?.status, !(200..<300).contains(status) {
                let room = AzureOneOffClient.errorBodyLimit - state.errorBody.count
                if room > 0 { state.errorBody.append(data.prefix(room)) }
                return nil
            }
            guard let status = state.head?.status, (200..<300).contains(status), !state.bodyTooLarge else { return nil }
            guard state.body.count + data.count <= AzureOneOffClient.bodyLimit else {
                state.bodyTooLarge = true
                state.body = Data()
                return state.task
            }
            state.body.append(data)
            return nil
        }
        tooLarge?.cancel()
    }

    func metricsCollected(_ transactions: [TransactionFacts]) {
        state.withLock { $0.transactions = transactions }
    }

    func completed(error: (any Error)?) {
        let (continuation, response): (CheckedContinuation<OneOffResponse, Never>?, OneOffResponse) =
            state.withLock { state in
                let status = state.head?.status
                let code = TransportFailure.urlErrorCode(
                    of: error, challengeRefused: state.challengeRefused, answered: status != nil)
                let canceledByUs = (state.canceledByCaller || state.bodyTooLarge)
                    && code == URLError.Code.cancelled.rawValue
                let report = TransportEvidence.report(
                    transactions: state.transactions, urlErrorCode: code, httpStatus: status,
                    bytesReceived: state.bytesReceived, canceledByUs: canceledByUs)
                let outcome = AttemptClassifier.classify(report)
                let response = OneOffResponse(
                    outcome: outcome, status: status, urlErrorCode: code,
                    unavailableReason: TransportFailure.unavailableReason(of: error),
                    contentType: state.head?.contentType, retryAfterSeconds: state.head?.retryAfterSeconds,
                    body: outcome == .complete ? state.body : Data(), errorBody: state.errorBody,
                    bodyTooLarge: state.bodyTooLarge,
                    canceledByCaller: state.canceledByCaller, seconds: max(0, Date().timeIntervalSince(state.startedAt)))
                let continuation = state.continuation
                state.continuation = nil
                state.task = nil
                state.body = Data()
                state.errorBody = Data()
                return (continuation, response)
            }
        continuation?.resume(returning: response)
    }
}
