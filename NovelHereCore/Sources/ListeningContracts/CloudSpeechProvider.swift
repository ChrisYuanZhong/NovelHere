import CoreModel
import Foundation
import Synchronization
import TTSConfig
import TTSControl

/// Which connection pool a request runs on: one URLSession per host and generation (PLAN
/// 6.7 rules 2 and 5). `CloudGate` raises a host's generation when the link degrades,
/// leaves `offline` or changes network; the check and the text request after it carry the
/// same key, so the check proves DNS, TCP and TLS from scratch and the text request reuses
/// the connection it opened.
///
/// It mirrors `TTSControl.SessionGeneration`, which only the gate can create; the public
/// initializer here is what lets a provider be tested without a gate.
///
/// The text request reuses the check's connection only when its `NetworkAllowance` is
/// `unrestricted`, the allowance a check is sent with: URLSession pools connections by the
/// `allows…Access` properties of the request (measured on loopback, AzureTTS). A request
/// that may not use cellular, expensive or constrained networks opens a connection of its
/// own, which the check did not prove.
///
/// Rule for the provider: the first time it sees a generation higher than the ones it has
/// for a host, it retires the older sessions of that host with `finishTasksAndInvalidate`
/// (responses still arriving finish) and creates a new one. It never invalidates a session
/// in a way that cancels running tasks.
///
/// A request or a check whose generation is **lower** than the newest one seen for its host
/// is not run at all: its session is retired, and a task created on an invalidated session
/// raises an Objective-C exception. The request ends at once with
/// `LocalRequestFailure.sessionRetired`, the check with `ProbeResult.failed` and -999; both
/// then go back through the gate, which hands out the current generation.
public struct SessionKey: Hashable, Sendable, CustomStringConvertible {
    public let host: HostKey
    public let generation: UInt64

    public init(host: HostKey, generation: UInt64) {
        self.host = host
        self.generation = generation
    }

    public init(host: HostKey, session: SessionGeneration) {
        self.init(host: host, generation: session.rawValue)
    }

    public var description: String { "\(host)#\(generation)" }
}

/// What a request may use. PLAN 6.7 rule 1: Low Data Mode and Wi-Fi-only are enforced on
/// the request itself, which then fails locally (-1009) and sends nothing.
///
/// Satellite (an ultra-constrained path, design-3 §6.3) is never used, whatever the
/// allowance: NovelHere does not opt in, every request says so
/// (`allowsUltraConstrainedNetworkAccess` false), and a path report whose path is
/// ultra-constrained is no path at all (`NetworkPathReport.isUltraConstrained`), so
/// nothing is sent on it, not even a check.
///
/// That refusal is the backstop, not the mechanism: the scheduler does not ask the gate
/// for a permit, and sends nothing, for a purpose whose allowance the latest path report
/// does not satisfy (`isSatisfied(by:)`), and looks again at the next report. Reachability
/// checks carry no allowance: a check belongs to the host, which playback may use on a
/// network that downloads may not.
public struct NetworkAllowance: Sendable, Hashable {
    public var allowsCellular: Bool
    /// Cellular and personal hotspots.
    public var allowsExpensive: Bool
    /// Low Data Mode.
    public var allowsConstrained: Bool

    public init(allowsCellular: Bool = true, allowsExpensive: Bool = true, allowsConstrained: Bool = true) {
        self.allowsCellular = allowsCellular
        self.allowsExpensive = allowsExpensive
        self.allowsConstrained = allowsConstrained
    }

    public static let unrestricted = NetworkAllowance()

    /// False when the network of `report` is one this allowance forbids: the primary
    /// interface is cellular, or the path is expensive or constrained, and that is not
    /// allowed. A report without a network (`.none`, `.unknown`) forbids nothing here; what
    /// happens then is the gate's decision.
    public func isSatisfied(by report: NetworkPathReport) -> Bool {
        guard let identity = report.path.identity else { return true }
        if !allowsCellular, identity.primary.kind == .cellular { return false }
        if !allowsExpensive, report.isExpensive { return false }
        if !allowsConstrained, report.isConstrained { return false }
        return true
    }
}

/// How much the listener needs a text request's answer now (decision 85): a hint the
/// provider passes to its transport (`URLSessionTask.priority`), so that on a slow link the
/// bytes of the piece the listener waits for or hears while it streams go before those of
/// pieces bought ahead, and those before a download's. Only a hint: the system may ignore
/// it, and with Azure's HTTP/2 server whether it changes anything must be measured on a
/// device. It is set when the request is sent and moved while it runs as the listener's
/// needs change (`CloudSpeechProvider.setPriority`); no request is ever canceled or
/// suspended to make room for another.
public enum TransportPriority: Sendable, Hashable {
    /// Audio must start: the piece the listener waits for, or hears while it arrives.
    case awaited
    /// A piece bought ahead of the playhead.
    case ahead
    /// The far part of the ahead buffer and the download's pieces.
    case background
}

public struct SynthesisRequestID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UUID

    public init(rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue.uuidString }
}

/// One text request to a cloud voice: the text of one piece, the voice to speak it with,
/// and where the key is. The provider builds the HTTP request from it at send time
/// (`AzureRequestBuilder.makeRequest`, `OpenAICompatibleRequestBuilder.makeRequest`),
/// reading the key through its `SecretStore` when the voice uses one.
///
/// It can only be made from a `TextToken`, which only `CloudGate.beginText` creates: text
/// cannot reach a provider without the gate's permission, a limiter slot and a ledger
/// reservation (PLAN 6.7; `TextToken`'s own contract).
///
/// The text is book text: the value prints without it.
public struct SynthesisRequest: Sendable {
    public let id: SynthesisRequestID
    /// The token's host and session generation.
    public let session: SessionKey
    /// `PlannedPiece.ttsText`: plain text, not escaped. The provider escapes it.
    public let text: String
    public let config: CloudVoiceConfig
    public let secret: SecretReference
    public let network: NetworkAllowance
    /// No total timeout (rule 5); the idle timeout is the voice's
    /// (`CloudVoiceConfig.idleTimeoutSeconds`: 10 s for Azure).
    public let timeouts: TextRequestTimeouts
    /// The hint for the transport (`TransportPriority`).
    public let priority: TransportPriority

    /// - Parameter config: its `host` must be the host the token was issued for; a
    ///   provider refuses a request where they differ (`LocalRequestFailure.configUnusable`).
    /// - Parameter timeouts: nil takes the voice's (`CloudVoiceConfig.idleTimeoutSeconds`).
    public init<ConfigID>(
        token: TextToken<ConfigID>,
        text: String,
        config: CloudVoiceConfig,
        secret: SecretReference,
        network: NetworkAllowance = .unrestricted,
        timeouts: TextRequestTimeouts? = nil,
        priority: TransportPriority = .ahead,
        id: SynthesisRequestID = SynthesisRequestID()
    ) {
        self.id = id
        session = SessionKey(host: token.host, session: token.session)
        self.text = text
        self.config = config
        self.secret = secret
        self.network = network
        self.timeouts = timeouts ?? TextRequestTimeouts(idleSeconds: config.idleTimeoutSeconds)
        self.priority = priority
    }

    /// A request to an Azure voice.
    public init<ConfigID>(
        token: TextToken<ConfigID>,
        text: String,
        config: AzureVoiceConfig,
        secret: SecretReference,
        network: NetworkAllowance = .unrestricted,
        timeouts: TextRequestTimeouts? = nil,
        priority: TransportPriority = .ahead,
        id: SynthesisRequestID = SynthesisRequestID()
    ) {
        self.init(
            token: token, text: text, config: .azure(config), secret: secret, network: network, timeouts: timeouts,
            priority: priority, id: id)
    }

    /// True when the config's host is the one the gate issued the token for.
    public var hostMatchesSession: Bool { HostKey(config.host) == session.host }
}

extension SynthesisRequest: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "SynthesisRequest(\(id), \(session), voice: \(config.voice), text: <\(text.count) characters>)"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(
            self,
            children: [
                "id": id, "session": session, "voice": config.voice, "secret": secret,
                "text": "<\(text.count) characters>",
            ],
            displayStyle: .struct
        )
    }
}

/// The status line and the few headers anyone reads.
public struct ResponseHead: Sendable, Equatable {
    public var status: Int
    /// `Content-Type`, lowercased, without parameters ("audio/mpeg").
    public var contentType: String?
    /// `Retry-After` in seconds from now, when the header is present (as a number of
    /// seconds or as a date).
    public var retryAfterSeconds: TimeInterval?

    public init(status: Int, contentType: String? = nil, retryAfterSeconds: TimeInterval? = nil) {
        self.status = status
        self.contentType = contentType
        self.retryAfterSeconds = retryAfterSeconds
    }

    /// False only when the answer names a type that is not audio ("text/html" from a
    /// portal or an intercepting proxy, "application/json"). An answer without a
    /// `Content-Type`, "application/octet-stream" and "application/audio" get the benefit of
    /// the doubt: audio that was paid for is never thrown away on a missing or loose header,
    /// the decoder judges it. "application/audio" is what SiliconFlow's speech API declares
    /// for its audio (decision 124). Compared without case or parameters.
    public var isAudio: Bool {
        guard let contentType else { return true }
        let mediaType = contentType.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        if mediaType.isEmpty { return true }
        return mediaType.hasPrefix("audio/") || Self.audioApplicationTypes.contains(mediaType)
    }

    /// The `application/` types taken as audio.
    private static let audioApplicationTypes: Set<String> = ["application/octet-stream", "application/audio"]
}

/// Why a request ended before URLSession was asked to send anything.
///
/// The gate is told `neverSentCause`, and for every cause but `policy` that changes nothing
/// in it: the link stays trusted, the slot is refunded and the same permit is offered again
/// at once. What keeps such a failure from being repeated once a second is therefore the
/// scheduler's job, case by case below.
public enum LocalRequestFailure: String, Sendable, Hashable, CaseIterable, Codable {
    /// The config cannot produce a request: its host is not a speech host of the service
    /// or not the host the token is for, or no usable key is stored for it. The gate puts
    /// the config in `configError`, which holds it until an edit or a retry tap.
    case configUnusable
    /// The secret store could not be read (for example before the first unlock). The
    /// scheduler sends no text for this config until a trigger: protected data became
    /// available, the config was edited, a retry tap, a play command. The UI is told.
    case secretStoreUnavailable
    /// The text has nothing a voice can say (PLAN 5.3: such a piece is never sent). The
    /// text pipeline should have skipped it; the scheduler treats the piece's sentences as
    /// excluded for every cloud voice (`AheadPlanner.Demand.excluded`) and plans on.
    case nothingToSay
    /// The request named a session generation older than the newest one the provider has
    /// seen for the host (see `SessionKey`). The scheduler asks the gate again; the permit
    /// it gets carries the current generation.
    case sessionRetired
    /// The DEBUG spend guard of the simulator's live Azure runs (`AzureSpendGuard`, design-2
    /// §2.5) refused the request: its budget of keyed requests or billed characters is
    /// used up. Nothing was built or sent. Only the guard produces it, and a Release build
    /// has no guard. Settled like an unusable config (`configError`), so the scheduler does
    /// not ask again until an edit or a retry tap.
    case spendGuard

    /// How `CloudGate.finishText` is told. An unusable config and a refusal of the spend
    /// guard are a `configError` (shown on the config, tried again after an edit or a retry
    /// tap); the others change nothing in the gate.
    public var neverSentCause: NeverSentCause {
        switch self {
        case .configUnusable, .spendGuard: .policy
        case .secretStoreUnavailable, .nothingToSay, .sessionRetired: .canceled
        }
    }
}

/// When things happened, in seconds on the provider's injected `TimeSource` (the clock the
/// gate is driven with).
public struct SynthesisTiming: Sendable, Equatable {
    /// `synthesize` was called.
    public var startedAt: TimeInterval
    /// The response head arrived; nil when none did.
    public var responseStartedAt: TimeInterval?
    /// The first body bytes arrived; nil when none did.
    public var firstByteAt: TimeInterval?
    /// The terminal event was produced.
    public var finishedAt: TimeInterval

    public init(
        startedAt: TimeInterval, responseStartedAt: TimeInterval? = nil,
        firstByteAt: TimeInterval? = nil, finishedAt: TimeInterval
    ) {
        self.startedAt = startedAt
        self.responseStartedAt = responseStartedAt
        self.firstByteAt = firstByteAt
        self.finishedAt = finishedAt
    }

    /// From sending to the last byte: what `LatencyModel` estimates.
    public var totalSeconds: TimeInterval { max(0, finishedAt - startedAt) }

    /// From sending to the first audio; nil when no body byte arrived.
    public var firstByteSeconds: TimeInterval? { firstByteAt.map { max(0, $0 - startedAt) } }

    /// PLAN 6.7 rule 4, "clean success": the response brought more listening time than it
    /// took to arrive. `audioSeconds` is the audio as stored, made at the listening speed
    /// (the renderer plays it at 1x), so its seconds are listening seconds.
    public func deliveredFasterThanPlayback(audioSeconds: TimeInterval) -> Bool {
        audioSeconds > totalSeconds
    }
}

/// The terminal event of a request: the evidence `AttemptClassifier` needs, as
/// URLSession reported it, and the transport facts the diagnostics log shows.
public struct SynthesisCompletion: Sendable, Equatable {
    /// Filled from the task's error and its `URLSessionTaskMetrics` through
    /// `TransportEvidence.report`: whether the request started, whether the body was
    /// written completely, the status, the bytes received, whether NovelHere canceled it.
    /// The provider leaves `audioIsInvalid` false: it does not decode; `outcome(audio:)` adds
    /// the decoder's format check.
    public var report: AttemptReport
    /// `Retry-After`, and what the body of a 429 or 403 says about quota. `.none` otherwise.
    public var hints: ServerHints
    /// Set when nothing was handed to URLSession; `report` then says "never started".
    public var localFailure: LocalRequestFailure?
    /// Why the system refused the request, when it says so (-1009 with a reason).
    public var unavailableReason: NetworkUnavailableReason?
    /// A 2xx answer arrived whose head was not audio (`ResponseHead.isAudio` false):
    /// something between the device and the service answered in its place. None of its
    /// body was forwarded.
    public var responseIsNotAudio: Bool
    /// How the end of the answer's body was marked (`TransportEvidence.bodyFraming`); nil
    /// when no answer arrived. For the diagnostics log only: whether an answer is whole is
    /// the transfer's end, on every framing (decision 81).
    public var bodyFraming: BodyFraming?
    /// `TransportEvidence.wasResent`: CFNetwork sent the request more than once, which
    /// PLAN 6.7 rule 5 says must not happen. The report already reads it as fully sent.
    public var wasResent: Bool
    /// `TransactionFacts.reusedConnection` of `TransportEvidence.lastAttempt`.
    public var reusedConnection: Bool
    /// `TransactionFacts.networkProtocol` of `TransportEvidence.lastAttempt`; nil when no
    /// network transaction started the request, or it named no protocol.
    public var networkProtocol: NetworkProtocol?
    public var timing: SynthesisTiming

    public init(
        report: AttemptReport,
        hints: ServerHints = .none,
        localFailure: LocalRequestFailure? = nil,
        unavailableReason: NetworkUnavailableReason? = nil,
        responseIsNotAudio: Bool = false,
        bodyFraming: BodyFraming? = nil,
        wasResent: Bool = false,
        reusedConnection: Bool = false,
        networkProtocol: NetworkProtocol? = nil,
        timing: SynthesisTiming
    ) {
        self.report = report
        self.hints = hints
        self.localFailure = localFailure
        self.unavailableReason = unavailableReason
        self.responseIsNotAudio = responseIsNotAudio
        self.bodyFraming = bodyFraming
        self.wasResent = wasResent
        self.reusedConnection = reusedConnection
        self.networkProtocol = networkProtocol
        self.timing = timing
    }

    /// The row of PLAN 6.7 "What an attempt costs" this request falls in. Three endings
    /// are sorted here before `AttemptClassifier` sees the report:
    /// - a local failure is never sent, with the cause `LocalRequestFailure` names;
    /// - a 2xx answer that is not audio did not come from the service: it is the
    ///   interception case of the plan's TLS row, `.neverSent(.tls)`. Nothing is counted,
    ///   the link is degraded and a check comes first; on a config that never worked it is
    ///   a `configError`. It is never `invalidAudio`, the provider's error (a piece error):
    ///   a page that is not audio is the network's doing, not the provider's;
    /// - a request that iOS refused because of its own `NetworkAllowance` (-1009 with a
    ///   `requestForbids...` reason) says nothing about the path, which playback may be
    ///   using at that moment: `.neverSent(.canceled)`, which changes nothing in the gate,
    ///   instead of `.noPath`, which would degrade the host for everything.
    ///
    /// Whether the answer arrived whole is the transfer's end alone (decision 81): a 2xx
    /// that ended without an error and was not canceled by us is whole, one that ended with
    /// an error is `startedThenDropped` (`TextResult.dropped`: nothing of it is kept),
    /// whatever its audio sounds like.
    ///
    /// - Parameter audio: the decoder's format check of the bytes of a 2xx answer
    ///   (`AnalyzedAudio.check`); the caller supplies it, the provider cannot. It counts
    ///   only for a 2xx audio answer whose transfer ended clean: anything but `.valid` makes
    ///   it `.invalidAudio`, the provider's error. The default, `.valid`, is for endings with
    ///   no audio to check.
    public func outcome(audio: ReceivedAudioCheck = .valid) -> AttemptOutcome {
        if let localFailure { return .neverSent(localFailure.neverSentCause) }
        if responseIsNotAudio, let status = report.httpStatus, (200..<300).contains(status) {
            return .neverSent(.tls)
        }
        var report = report
        report.audioIsInvalid = !audio.isValid
        let outcome = AttemptClassifier.classify(report)
        if outcome == .neverSent(.noPath), unavailableReason?.isRequestRestriction == true {
            return .neverSent(.canceled)
        }
        return outcome
    }
}

public enum SynthesisEvent: Sendable, Equatable {
    /// The status line arrived. At most once, before any `bytes`.
    case responseStarted(ResponseHead)
    /// Audio bytes of a 2xx response whose head is audio (`ResponseHead.isAudio`), in
    /// order, as URLSession delivered them. Any other body is never forwarded: the provider
    /// reads what it needs for `ServerHints` from an error answer and drops the rest.
    case bytes(Data)
    /// The request is over. Exactly once, last.
    case finished(SynthesisCompletion)
}

/// Where the events of one request go: `responseStarted`? `bytes`* `finished`.
///
/// Events are pushed, not pulled. A stream the caller iterates would end for good the
/// moment the iterating task is canceled, while the request it belongs to runs on and is
/// billed: every later byte and the `finished` event, without which the gate token is
/// never settled, would have nowhere to go.
///
/// Implemented by `Listening`'s scheduler (one receiver per request) and by
/// `SynthesisEventQueue`. Called by the provider.
///
/// Invariants:
/// - `receive` is called once per event, in order, never twice at the same time for one
///   request, on a thread of the provider's, and never from inside the `synthesize` call
///   that started the request.
/// - It returns quickly and does not block: the provider's other requests wait behind it.
///   It hands the event on (to a `SynthesisEventQueue`, an actor's mailbox).
/// - The provider keeps the receiver alive until it has delivered `finished`, then lets go
///   of it. Nothing is delivered after `finished`.
public protocol SynthesisReceiver: Sendable {
    func receive(_ event: SynthesisEvent)
}

/// A cloud voice: sends one piece of text and streams back the audio (PLAN 5.3, 6.12).
///
/// Implemented by `AzureTTS` (URLSession) and by scripted fakes in tests. Called by
/// `Listening`'s scheduler, once per `TextToken`.
///
/// Invariants:
/// - `synthesize` returns at once and never throws. Every way a request can end, including
///   "no key stored" and "refused before a packet left", arrives as the one `finished`
///   event.
/// - Every event reaches the receiver; none is dropped, and the transfer is not slowed
///   down by what the receiver does with them.
/// - **The transfer does not belong to any task.** Canceling the task that called
///   `synthesize`, or any task that consumes what the receiver hands on, does not cancel
///   the HTTP request (PLAN 6.7 rule 5: a response that is delivering is never aborted by
///   us). The caller writes the bytes to the audio store whether or not anything is still
///   waiting to play them, in code that outlives seeks and pauses.
/// - Only `cancel` stops a request, and the caller uses it only when
///   `CloudGate.cancellationAdvice` says `.mayCancel` (the interface the request started on
///   is gone and nothing arrived for 3 s). The request then ends with a `finished` event
///   whose report has `canceledByUs` set.
/// - No total timeout; the idle timeout is `request.timeouts.idleSeconds`. The request is
///   never retried, redirected to another host or resumed by the provider or by URLSession,
///   and never answered from a cache: the session has no URL cache and requests ignore
///   local cache data, so the task's metrics describe the network and nothing else
///   (`TransportEvidence`).
/// - The key appears in the outgoing header and nowhere else: not in an event, an error, a
///   log line or a description.
/// - An authentication challenge (Basic, Digest, NTLM, Negotiate, from the service or a
///   proxy) is never answered: the request ends as the status that carried it (401, 407)
///   with no body read, or with -1013 (`userAuthenticationRequired`) when no HTTP answer
///   came with it. Nothing is sent to whoever asked. Checking the server's certificate,
///   and a client-certificate request, stay with the system.
public protocol CloudSpeechProvider: Sendable {
    func synthesize(_ request: SynthesisRequest, to receiver: any SynthesisReceiver)
    /// Cancels a running request. Unknown and finished ids are ignored.
    func cancel(_ id: SynthesisRequestID)
    /// Moves a running request to another transport hint (`TransportPriority`): nothing
    /// else about it changes. Unknown and finished ids are ignored.
    func setPriority(_ priority: TransportPriority, of id: SynthesisRequestID)
}

/// A `SynthesisReceiver` that keeps the events of one request until they are asked for.
/// For a consumer that wants to `await` them: `Listening`'s per-request code, and tests.
///
/// Canceling a task that waits in `next` loses nothing: the events stay queued, and the
/// next call, from any task, continues where the canceled one stopped.
public final class SynthesisEventQueue: SynthesisReceiver {
    private typealias Waiter = CheckedContinuation<SynthesisEvent?, any Error>

    private struct State {
        var pending: [SynthesisEvent] = []
        /// `finished` was received: nothing is accepted after it.
        var isComplete = false
        /// `finished` was handed out: `next` returns nil from now on.
        var isDrained = false
        var waiters: [(id: UInt64, continuation: Waiter)] = []
        var lastWaiterID: UInt64 = 0
    }

    private let state = Mutex(State())

    public init() {}

    public func receive(_ event: SynthesisEvent) {
        var resumed: [(Waiter, SynthesisEvent?)] = []
        state.withLock { state in
            guard !state.isComplete else { return }
            if case .finished = event { state.isComplete = true }
            guard !state.waiters.isEmpty else {
                state.pending.append(event)
                return
            }
            resumed.append((state.waiters.removeFirst().continuation, event))
            if state.isComplete {
                state.isDrained = true
                resumed += state.waiters.map { ($0.continuation, nil) }
                state.waiters = []
            }
        }
        for (waiter, event) in resumed { waiter.resume(returning: event) }
    }

    /// The next event in order, waiting for it if need be; nil once `finished` has been
    /// returned. Throws `CancellationError` when the task is canceled while it waits.
    public func next() async throws -> SynthesisEvent? {
        let id = state.withLock { state in
            state.lastWaiterID += 1
            return state.lastWaiterID
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: Waiter) in
                let answer: Result<SynthesisEvent?, any Error>? = state.withLock { state in
                    if !state.pending.isEmpty {
                        let event = state.pending.removeFirst()
                        if case .finished = event { state.isDrained = true }
                        return .success(event)
                    }
                    if state.isDrained { return .success(nil) }
                    // The handler below found no waiter if it ran before this point.
                    if Task.isCancelled { return .failure(CancellationError()) }
                    state.waiters.append((id, continuation))
                    return nil
                }
                if let answer { continuation.resume(with: answer) }
            }
        } onCancel: {
            let waiter: Waiter? = state.withLock { state in
                guard let index = state.waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return state.waiters.remove(at: index).continuation
            }
            waiter?.resume(throwing: CancellationError())
        }
    }
}
