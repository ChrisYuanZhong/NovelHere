import Foundation
import Synchronization
import TTSControl

/// One line of the on-device diagnostics log (PLAN 12: request outcome, status,
/// `Retry-After`, latency, state transitions, lifecycle events; no book text, no key;
/// exportable).
///
/// Every payload is made of numbers, flags, closed enums and `DiagnosticLabel`s. There is
/// no `String` anywhere in it, so book text and keys have no field to travel in; keep it
/// that way when adding a case (a test walks every payload and fails on a `String`).
/// The label fields can be read by everyone and set only by the payload's own initialiser,
/// which hashes ids and takes a host from a `HostKey`: no other module can put a label of
/// its own making into an event.
public enum DiagnosticEvent: Sendable, Equatable, Codable {
    /// The cases without their payloads: the column a log is filtered by.
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        case request, check, cloudState, networkPath, lifecycle, playback, storage
    }

    /// A text request ended.
    case request(RequestDiagnostic)
    /// A reachability check ended.
    case check(CheckDiagnostic)
    /// A config moved from one state of PLAN 6.7 to another.
    case cloudState(CloudStateDiagnostic)
    /// The path monitor reported.
    case networkPath(PathDiagnostic)
    /// App and audio-session lifecycle (PLAN 7).
    case lifecycle(LifecycleDiagnostic)
    /// What the renderer and the coordinator did.
    case playback(PlaybackDiagnostic)
    /// What happened to stored audio and to the database.
    case storage(StorageDiagnostic)

    public var kind: Kind {
        switch self {
        case .request: .request
        case .check: .check
        case .cloudState: .cloudState
        case .networkPath: .networkPath
        case .lifecycle: .lifecycle
        case .playback: .playback
        case .storage: .storage
        }
    }
}

/// Where diagnostics go.
///
/// Implemented by `Storage` (the `diagnostic` table, stamped with the wall-clock time of
/// the call, pruned to a bounded size) and by `InMemoryDiagnostics` in tests. Called by
/// `Listening` (requests, checks, states, paths, lifecycle, playback) and `AudioStore`
/// (storage).
///
/// Invariants: `record` returns at once, never throws and never blocks on the database; a
/// failure to write a diagnostic is dropped silently. Events are kept in call order.
public protocol DiagnosticsSink: Sendable {
    func record(_ event: DiagnosticEvent)
}

/// Collects events in memory, for tests and previews.
public final class InMemoryDiagnostics: DiagnosticsSink {
    private let recorded = Mutex<[DiagnosticEvent]>([])

    public init() {}

    public func record(_ event: DiagnosticEvent) {
        recorded.withLock { $0.append(event) }
    }

    /// Everything recorded so far, in order.
    public var events: [DiagnosticEvent] { recorded.withLock { $0 } }
}

// MARK: - Requests and checks

public struct RequestDiagnostic: Sendable, Equatable, Codable {
    /// `AttemptOutcome`, flattened.
    public enum Outcome: String, Sendable, Hashable, Codable, CaseIterable {
        case neverSentNoPath, neverSentDNS, neverSentConnection, neverSentTLS, neverSentPolicy, neverSentCancelled
        case notFullySent, httpStatus, possiblySent, startedThenDropped, silentAudio, complete

        public init(_ outcome: AttemptOutcome) {
            self = switch outcome {
            case .neverSent(.noPath): .neverSentNoPath
            case .neverSent(.dns): .neverSentDNS
            case .neverSent(.connection): .neverSentConnection
            case .neverSent(.tls): .neverSentTLS
            case .neverSent(.policy): .neverSentPolicy
            case .neverSent(.cancelled): .neverSentCancelled
            case .notFullySent: .notFullySent
            case .httpStatus: .httpStatus
            case .possiblySent: .possiblySent
            case .startedThenDropped: .startedThenDropped
            case .silentAudio: .silentAudio
            case .complete: .complete
            }
        }
    }

    public enum Purpose: String, Sendable, Hashable, Codable, CaseIterable {
        case playback, interactive, buffering

        public init(_ purpose: TextPurpose) {
            self = switch purpose {
            case .playback: .playback
            case .interactive: .interactive
            case .buffering: .buffering
            }
        }
    }

    /// The config's id, hashed.
    public private(set) var config: DiagnosticLabel
    public private(set) var host: DiagnosticLabel
    public var sessionGeneration: UInt64
    public var purpose: Purpose
    /// Characters of TTS text in the piece.
    public var characters: Int
    /// Counted characters reserved, received (audio kept) and lost.
    public var reservedCounted: Int
    public var receivedCounted: Int
    public var lostCounted: Int
    public var outcome: Outcome
    public var status: Int?
    public var urlErrorCode: Int?
    public var cancelledByUs: Bool
    /// Why nothing was handed to URLSession, when that is how the request ended: "no key
    /// stored" and "Keychain locked" are otherwise the same never-sent line.
    public var localFailure: LocalRequestFailure?
    /// Why iOS refused the request, when it says so (cellular data off for HereBook, a
    /// Wi-Fi-only request on cellular).
    public var unavailableReason: NetworkUnavailableReason?
    /// A 2xx answer that was not audio (a portal or a proxy answered).
    public var responseIsNotAudio: Bool
    /// `SynthesisCompletion.endOfBodyUnverified`: HTTP/1.x audio without a length, whose
    /// end only the audio could confirm.
    public var endOfBodyUnverified: Bool
    /// `SynthesisCompletion.wasResent`: CFNetwork sent the request twice.
    public var wasResent: Bool
    /// `SynthesisCompletion.reusedConnection`.
    public var reusedConnection: Bool
    /// `SynthesisCompletion.networkProtocol`.
    public var networkProtocol: NetworkProtocol?
    public var bytesReceived: Int
    public var retryAfterSeconds: Double?
    /// Latency: from sending to the first audio byte, and to the end.
    public var firstByteSeconds: Double?
    public var totalSeconds: Double

    /// From what the scheduler holds when a request is settled.
    ///
    /// - Parameters:
    ///   - configID: hashed here; the id itself is not stored.
    ///   - settlement: of `CloudGate.finishText`; its outcome includes the decoder's
    ///     verdict on the audio (silent, cut), which `completion` cannot know.
    public init(
        configID: String, session: SessionKey, purpose: TextPurpose, characters: Int,
        completion: SynthesisCompletion, settlement: TextSettlement
    ) {
        config = .hashed(configID)
        host = DiagnosticLabel(orHashOf: session.host.host)
        sessionGeneration = session.generation
        self.purpose = Purpose(purpose)
        self.characters = characters
        reservedCounted = settlement.usage.reserved
        receivedCounted = settlement.usage.received
        lostCounted = settlement.usage.lost
        outcome = Outcome(settlement.outcome)
        status = completion.report.httpStatus
        urlErrorCode = completion.report.urlErrorCode
        cancelledByUs = completion.report.cancelledByUs
        localFailure = completion.localFailure
        unavailableReason = completion.unavailableReason
        responseIsNotAudio = completion.responseIsNotAudio
        endOfBodyUnverified = completion.endOfBodyUnverified
        wasResent = completion.wasResent
        reusedConnection = completion.reusedConnection
        networkProtocol = completion.networkProtocol
        bytesReceived = completion.report.bytesReceived
        retryAfterSeconds = completion.hints.retryAfter
        firstByteSeconds = completion.timing.firstByteSeconds
        totalSeconds = completion.timing.totalSeconds
    }
}

public struct CheckDiagnostic: Sendable, Equatable, Codable {
    /// `CheckResult`, flattened.
    public enum Result: String, Sendable, Hashable, Codable, CaseIterable {
        case answered, certificateFailure, noAnswer, noPath, refusedByPolicy

        public init(_ result: CheckResult) {
            self = switch result {
            case .answered: .answered
            case .certificateFailure: .certificateFailure
            case .noAnswer: .noAnswer
            case .noPath: .noPath
            case .refusedByPolicy: .refusedByPolicy
            }
        }
    }

    public enum Verdict: String, Sendable, Hashable, Codable, CaseIterable {
        case passed, failed, serverTrouble

        public init(_ verdict: CheckVerdict) {
            self = switch verdict {
            case .passed: .passed
            case .failed: .failed
            case .serverTrouble: .serverTrouble
            }
        }
    }

    public private(set) var host: DiagnosticLabel
    public var sessionGeneration: UInt64
    /// Forced by a retry tap or playback command while the report said "no path".
    public var isForced: Bool
    public var result: Result
    public var verdict: Verdict
    public var status: Int?
    public var roundTripSeconds: Double?
    public var urlErrorCode: Int?
    public var unavailableReason: NetworkUnavailableReason?

    public init(request: ProbeRequest, isForced: Bool, result: ProbeResult) {
        host = DiagnosticLabel(orHashOf: request.session.host.host)
        sessionGeneration = request.session.generation
        self.isForced = isForced
        self.result = Result(result.check)
        verdict = Verdict(ReachabilityCheck.verdict(for: result.check))
        if case .answered(let status, let roundTrip) = result.check {
            self.status = status
            roundTripSeconds = roundTrip
        }
        urlErrorCode = result.urlErrorCode
        unavailableReason = result.unavailableReason
    }
}

// MARK: - States and paths

public struct CloudStateDiagnostic: Sendable, Equatable, Codable {
    /// `CloudState` without its payloads.
    public enum State: String, Sendable, Hashable, Codable, CaseIterable {
        case healthy, offline, degraded, recovering, serverTrouble, rateLimited
        case quotaSuspected, quotaExhausted, authFailed, configError

        public init(_ state: CloudState) {
            self = switch state {
            case .healthy: .healthy
            case .offline: .offline
            case .degraded: .degraded
            case .recovering: .recovering
            case .serverTrouble: .serverTrouble
            case .rateLimited: .rateLimited
            case .quotaSuspected: .quotaSuspected
            case .quotaExhausted: .quotaExhausted
            case .authFailed: .authFailed
            case .configError: .configError
            }
        }
    }

    /// The config's id, hashed.
    public private(set) var config: DiagnosticLabel
    public var from: State
    public var to: State
    /// `rateLimited`: consecutive 429 answers so far.
    public var consecutiveRejections: Int?

    public init(configID: String, from: CloudState, to: CloudState) {
        config = .hashed(configID)
        self.from = State(from)
        self.to = State(to)
        if case .rateLimited(_, let consecutive) = to { consecutiveRejections = consecutive }
    }
}

public struct PathDiagnostic: Sendable, Equatable, Codable {
    public enum Status: String, Sendable, Hashable, Codable, CaseIterable {
        case unknown, none, available
    }

    public enum Interface: String, Sendable, Hashable, Codable, CaseIterable {
        case wifi, cellular, wired, other

        public init(_ kind: NetworkInterfaceKind) {
            self = switch kind {
            case .wifi: .wifi
            case .cellular: .cellular
            case .wired: .wired
            case .other: .other
            }
        }
    }

    public var status: Status
    /// The primary interface of an available path.
    public var interface: Interface?
    public var vpnActive: Bool
    public var isConstrained: Bool
    public var isExpensive: Bool
    public var unavailableReason: NetworkUnavailableReason?

    public init(_ report: NetworkPathReport) {
        switch report.path {
        case .unknown:
            status = .unknown
            vpnActive = false
        case .none:
            status = .none
            vpnActive = false
        case .available(let identity, _):
            status = .available
            interface = Interface(identity.primary.kind)
            vpnActive = identity.vpnActive
        }
        isConstrained = report.isConstrained
        isExpensive = report.isExpensive
        unavailableReason = report.unavailableReason
    }
}

// MARK: - Lifecycle, playback, storage

public struct LifecycleDiagnostic: Sendable, Equatable, Codable {
    public enum Event: String, Sendable, Hashable, Codable, CaseIterable {
        case launched, enteredForeground, enteredBackground, resumedFromSuspension
        case playRequested, pauseRequested, stopRequested
        case graceWindowEnded
        case backgroundTaskBegan, backgroundTaskEnded, backgroundTaskExpired
        case sessionActivated, sessionActivationFailed, sessionDeactivated
        case sessionInterrupted, sessionInterruptionEnded, routeChanged, mediaServicesReset
        case engineStartFailed
        case sleepTimerFired
    }

    public var event: Event
    /// An error or reason code that belongs to the event (an `OSStatus`, an interruption
    /// reason, which remote command).
    public var code: Int?
    /// A duration that belongs to the event (how long the pause lasted before a resume).
    public var seconds: Double?

    public init(_ event: Event, code: Int? = nil, seconds: Double? = nil) {
        self.event = event
        self.code = code
        self.seconds = seconds
    }
}

public struct PlaybackDiagnostic: Sendable, Equatable, Codable {
    public enum Event: String, Sendable, Hashable, Codable, CaseIterable {
        case itemStarted, stalled, recovered, itemFinished, itemFailed, engineReset
        case rateChanged, seeked
        /// The buffer ran out and playback waits for the cloud.
        case waitingForNetwork
        case localVoiceStarted, cloudVoiceResumed
        case endOfBook

        public init(_ event: RendererEvent) {
            self = switch event {
            case .started: .itemStarted
            case .stalled: .stalled
            case .recovered: .recovered
            case .finished: .itemFinished
            case .failed: .itemFailed
            case .engineReset: .engineReset
            }
        }
    }

    public var event: Event
    /// A number that belongs to the event: the new rate, seconds of a stall, seconds
    /// buffered when it happened.
    public var value: Double?

    public init(_ event: Event, value: Double? = nil) {
        self.event = event
        self.value = value
    }
}

public struct StorageDiagnostic: Sendable, Equatable, Codable {
    public enum Event: String, Sendable, Hashable, Codable, CaseIterable {
        /// Launch reconciliation of the index with the files: `count` rows or files
        /// removed, `bytes` freed.
        case reconciled
        /// Retention removed `count` pieces.
        case evicted
        case pieceStored, pieceSalvaged, pieceDiscarded
        /// A range was recorded as unusable for a voice (`PieceState.unusable`).
        case pieceUnusable
        /// Launch reconciliation found `count` leftovers of a killed process to salvage.
        case leftoversFound
        case writeFailed, readFailed
        case migrated
    }

    public var event: Event
    public var count: Int
    public var bytes: Int64
    /// `errno` or a database result code, for the failures.
    public var code: Int?

    public init(_ event: Event, count: Int = 1, bytes: Int64 = 0, code: Int? = nil) {
        self.event = event
        self.count = count
        self.bytes = bytes
        self.code = code
    }
}
