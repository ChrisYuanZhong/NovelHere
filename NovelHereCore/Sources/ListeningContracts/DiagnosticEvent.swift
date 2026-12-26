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
/// The label fields can be read by everyone and set only by the payload's own initializer,
/// which hashes ids and takes a host from a `HostKey`: no other module can put a label of
/// its own making into an event.
public enum DiagnosticEvent: Sendable, Equatable, Codable {
    /// The cases without their payloads: the column a log is filtered by.
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        case request, check, cloudState, networkPath, lifecycle, playback, storage, startup, intent, font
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
    /// One stage of a start, a seek or a speed change, from the command to the first audio
    /// (design-2 §2.4: the startup trace).
    case startup(StartupDiagnostic)
    /// An App Intent ran: from Siri, the Shortcuts app, Spotlight or the Action button
    /// (requests-9).
    case intent(IntentDiagnostic)
    /// One of Apple's downloadable fonts was matched (decision 79).
    case font(FontDiagnostic)

    public var kind: Kind {
        switch self {
        case .request: .request
        case .check: .check
        case .cloudState: .cloudState
        case .networkPath: .networkPath
        case .lifecycle: .lifecycle
        case .playback: .playback
        case .storage: .storage
        case .startup: .startup
        case .intent: .intent
        case .font: .font
        }
    }
}

/// Where diagnostics go.
///
/// Implemented by `Storage` (the `diagnostic` table, stamped with the wall-clock time of
/// the call, pruned to a bounded size) and by `InMemoryDiagnostics` in tests. Called by
/// `Listening` (requests, checks, states, paths, lifecycle, playback), `AudioStore`
/// (storage), and the app through the facade: its App Intents (intents) and its matches of
/// Apple's fonts (fonts).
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
    ///
    /// `cutAudio` and `silentAudio` are never written since decision 81; they stay so that
    /// the lines of earlier builds still read: a 2xx whose transfer ended clean but whose
    /// audio a closing-silence threshold took for cut (decision 80), and one judged silent
    /// or under half a second.
    public enum Outcome: String, Sendable, Hashable, Codable, CaseIterable {
        case neverSentNoPath, neverSentDNS, neverSentConnection, neverSentTLS, neverSentPolicy, neverSentCanceled
        case notFullySent, httpStatus, possiblySent, startedThenDropped, invalidAudio, complete
        case cutAudio, silentAudio

        public init(_ outcome: AttemptOutcome) {
            self = switch outcome {
            case .neverSent(.noPath): .neverSentNoPath
            case .neverSent(.dns): .neverSentDNS
            case .neverSent(.connection): .neverSentConnection
            case .neverSent(.tls): .neverSentTLS
            case .neverSent(.policy): .neverSentPolicy
            case .neverSent(.canceled): .neverSentCanceled
            case .notFullySent: .notFullySent
            case .httpStatus: .httpStatus
            case .possiblySent: .possiblySent
            case .startedThenDropped: .startedThenDropped
            case .invalidAudio: .invalidAudio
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
    public var canceledByUs: Bool
    /// Why nothing was handed to URLSession, when that is how the request ended: "no key
    /// stored" and "Keychain locked" are otherwise the same never-sent line.
    public var localFailure: LocalRequestFailure?
    /// Why iOS refused the request, when it says so (cellular data off for NovelHere, a
    /// Wi-Fi-only request on cellular).
    public var unavailableReason: NetworkUnavailableReason?
    /// A 2xx answer that was not audio (a portal or a proxy answered).
    public var responseIsNotAudio: Bool
    /// `SynthesisCompletion.bodyFraming`: how the end of the answer's body was marked; nil
    /// when no answer arrived, and in entries written before decision 81.
    public var bodyFraming: BodyFraming?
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
    /// What arrived of a 2xx audio answer, and the fact that decided its fate (decision 81):
    /// how its transfer ended, its frames and their length, the format check. Nil for every
    /// other answer, when the store did not follow the bytes, and in entries written before
    /// decision 81.
    public var audio: ReceivedAudioDiagnostic?

    /// From what the scheduler holds when a request is settled.
    ///
    /// - Parameters:
    ///   - configID: hashed here; the id itself is not stored.
    ///   - settlement: of `CloudGate.finishText`; its outcome includes the decoder's format
    ///     check (`invalidAudio`), which `completion` cannot know.
    ///   - audio: what the decoder found in a 2xx audio answer.
    public init(
        configID: String, session: SessionKey, purpose: TextPurpose, characters: Int,
        completion: SynthesisCompletion, settlement: TextSettlement, audio: ReceivedAudioDiagnostic? = nil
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
        canceledByUs = completion.report.canceledByUs
        localFailure = completion.localFailure
        unavailableReason = completion.unavailableReason
        responseIsNotAudio = completion.responseIsNotAudio
        bodyFraming = completion.bodyFraming
        wasResent = completion.wasResent
        reusedConnection = completion.reusedConnection
        networkProtocol = completion.networkProtocol
        bytesReceived = completion.report.bytesReceived
        retryAfterSeconds = completion.hints.retryAfter
        firstByteSeconds = completion.timing.firstByteSeconds
        totalSeconds = completion.timing.totalSeconds
        self.audio = audio
    }
}

/// What arrived of a 2xx audio answer (decision 81): numbers, a flag and closed enums.
public struct ReceivedAudioDiagnostic: Sendable, Equatable, Codable {
    /// How the transfer ended: the fact that says whether the answer is whole.
    public enum TransferEnd: String, Sendable, Hashable, Codable, CaseIterable {
        /// Without an error: whole, whatever the audio sounds like.
        case clean
        /// With an error, or canceled by us: nothing of it is kept; it is asked for again.
        case broken
    }

    public var transferEnd: TransferEnd
    /// The format check of the bytes (`AnalyzedAudio.check`). After a broken transfer a
    /// frame cut off at the end is expected and decides nothing.
    public var check: ReceivedAudioCheck
    /// Whole frames decoded.
    public var frames: Int
    /// Milliseconds of audio in them, at 1x.
    public var audioMilliseconds: Int
    /// Bytes outside the frames (a frame cut off at the end included).
    public var strayBytes: Int

    public init(transferEnd: TransferEnd, check: ReceivedAudioCheck, frames: Int, audioSeconds: Double, strayBytes: Int) {
        self.transferEnd = transferEnd
        self.check = check
        self.frames = frames
        audioMilliseconds = audioSeconds.isFinite ? Int((max(0, audioSeconds) * 1000).rounded()) : 0
        self.strayBytes = strayBytes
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
    /// True for a satellite path, which counts as no path (`NetworkPathReport
    /// .isUltraConstrained`); nil otherwise, and in entries written before it existed.
    public var isUltraConstrained: Bool?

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
        isUltraConstrained = report.isUltraConstrained ? true : nil
    }
}

// MARK: - Lifecycle, playback, storage

public struct LifecycleDiagnostic: Sendable, Equatable, Codable {
    public enum Event: String, Sendable, Hashable, Codable, CaseIterable {
        case launched, enteredForeground, enteredBackground, resumedFromSuspension
        case playRequested, pauseRequested, stopRequested
        case graceWindowEnded
        /// The background task after a pause (`code` nil), or the one an activation retry
        /// holds while it lasts (`code` 1, see `activationRetryScheduled`).
        case backgroundTaskBegan, backgroundTaskEnded, backgroundTaskExpired
        case sessionActivated, sessionActivationFailed, sessionDeactivated
        /// The system deactivated the session: `source` and `code` say what the system said
        /// (the raw deactivation source and interruption reason, see `source`).
        case sessionInterrupted
        /// `code`: 1 when the system recommended resuming, 0 when not, 2 when it did not and
        /// playback resumed after a brief interruption anyway (Resume After Short
        /// Interruptions, requests-8 decision 60); `seconds`: how long it lasted.
        case sessionInterruptionEnded
        /// `code`: the raw `AVAudioSession.RouteChangeReason` (0 unknown, 1 new device
        /// available, 2 old device unavailable: the output in use went away, 3 category
        /// change, 4 override, 6 wake from sleep, 7 no suitable route for the category,
        /// 8 route configuration change); `previousRoute`: the outputs before the change.
        /// Test builds up to 9 wrote 1 when the output in use went away and 0 for any other
        /// change, and no `previousRoute`.
        case routeChanged
        case mediaServicesReset
        case engineStartAttempt, engineStartFailed, engineConfigurationChanged
        case sessionOperation
        case sleepTimerFired
        /// A remote command arrived (the lock screen, Control Center, headphones, CarPlay, a
        /// steering wheel): `code` says which (`RemoteCommand.diagnosticCode`).
        case remoteCommand
        /// The command could not be carried out; `code` as for `remoteCommand`.
        case remoteCommandFailed
        /// The command was not carried out because the open book has no listening position
        /// (stopped in the app, or never listened to, decision 68): a play, toggle or move;
        /// `code` as for `remoteCommand`.
        case remoteCommandIgnored
        /// The app's Stop cleared a book's listening position (decision 68): `code` where it
        /// was pressed (1 the reader's bar, 2 the mini player, 3 the full player, 4 Listen).
        case listeningCleared
        /// The system refused to activate the session for a resume or a play with `'!pla'`
        /// (`AVAudioSessionErrorCodeCannotStartPlaying`), and the activation will be tried
        /// again: `code` the retry's number (1 for the first), `seconds` when it is due,
        /// counted from the first failure.
        case activationRetryScheduled
        /// A retry activated the session and playback goes on: `code` the retry's number,
        /// `seconds` since the first failure.
        case activationRetrySucceeded
        /// No more retries (their time is up, one failed otherwise, or the system expired
        /// their background task); playback stays paused: `code` the retries made,
        /// `seconds` since the first failure.
        case activationRetryGaveUp
        /// A command, a new interruption, the output going away or closing the book ended
        /// the retries: `code` the retries made, `seconds` since the first failure. (A play
        /// refused during a resume's retries does not end them: they go on for it, logged
        /// as `activationRetryScheduled`.)
        case activationRetryCanceled
        /// Legacy interruption checks, kept for older diagnostic logs: what the other apps
        /// play, looked at before the book joins them. `code` 0 nothing, 1 only audio that
        /// mixes with any app's, 2 primary audio (music, a video); `seconds` since the
        /// interruption began; `attempt` is the one-based check number.
        case otherAudioChecked
        /// Session decisions. Same audio codes as otherAudioChecked, independent of interruption retries.
        case audioBeforeActivation, audioAfterActivation, audioClaimChecked, otherAudioStopHint
        /// The book goes on together with the app that interrupted it: `seconds` since the
        /// interruption began, `attempt` is the one-based check number.
        case rejoinedOtherAudio
        /// The interruption continues. Code 0 means skipped, 1 means activation or playback failed.
        /// In builds through 340 the code counted timed checks.
        case rejoinEnded
        /// The book has the output to itself again, and with it the Lock Screen and the
        /// headphones' buttons.
        case audioClaimed
    }

    /// One actual AVAudioEngine.start call, including successful starts for comparison.
    /// Only machine values. Never log NSError descriptions, userInfo or device names.
    public struct EngineStart: Sendable, Equatable, Codable {
        public var initialOutputRate: Double?
        public var initialOutputChannels: Int?
        public var outputRate: Double?
        public var outputChannels: Int?
        public var previousStarts: Int
        public var sampleRate: Double
        public var channels: Int
        public var otherPlaying: Bool
        public var primaryPlaying: Bool
        public var errorDomain: DiagnosticLabel?
        public var underlyingDomain: DiagnosticLabel?
        public var underlyingCode: Int?

        public init(previousStarts: Int, sampleRate: Double, channels: Int, otherPlaying: Bool,
                    primaryPlaying: Bool, error: NSError?) {
            self.previousStarts = previousStarts
            self.sampleRate = sampleRate.isFinite ? sampleRate : 0
            self.channels = channels
            self.otherPlaying = otherPlaying
            self.primaryPlaying = primaryPlaying
            errorDomain = error.map { DiagnosticLabel(orHashOf: $0.domain) }
            let underlying = error?.userInfo[NSUnderlyingErrorKey] as? NSError
            underlyingDomain = underlying.map { DiagnosticLabel(orHashOf: $0.domain) }
            underlyingCode = underlying?.code
        }
    }

    /// Captures the actual session configuration around one system call.
    /// The enclosing lifecycle code is the failure code, if any.
    public struct SessionOperation: Sendable, Equatable, Codable {
        public enum Stage: String, Sendable, Codable { case category, activate, deactivate }
        public struct Configuration: Sendable, Equatable, Codable {
            public let category: DiagnosticLabel
            public let mode: DiagnosticLabel
            public let options: UInt
            public let otherPlaying: Bool?
            public let primaryPlaying: Bool?
            public init(category: String, mode: String, options: UInt, otherPlaying: Bool? = nil, primaryPlaying: Bool? = nil) {
                self.otherPlaying = otherPlaying
                self.primaryPlaying = primaryPlaying
                self.category = DiagnosticLabel(orHashOf: category)
                self.mode = DiagnosticLabel(orHashOf: mode)
                self.options = options
            }
        }
        public let stage: Stage
        public let before: Configuration
        public let after: Configuration
        public let applicationState: Int
        public let errorDomain: DiagnosticLabel?
        public let underlyingCode: Int?

        public init(stage: Stage, before: Configuration, after: Configuration, applicationState: Int, error: NSError?) {
            self.stage = stage
            self.before = before
            self.after = after
            self.applicationState = applicationState
            errorDomain = error.map { DiagnosticLabel(orHashOf: $0.domain) }
            underlyingCode = (error?.userInfo[NSUnderlyingErrorKey] as? NSError)?.code
        }
    }

    public var sessionOperation: SessionOperation?
    public var engineStart: EngineStart?
    public var event: Event
    /// An error or reason code that belongs to the event (an `OSStatus`, an interruption
    /// reason, which remote command).
    public var code: Int?
    /// A duration that belongs to the event (how long the pause lasted before a resume).
    public var seconds: Double?
    /// Where the audio went (the output ports' kinds, never device names) for the session's
    /// events and remote commands, so a log tells a car from headphones.
    public var route: [AudioPort]?
    /// `routeChanged`: where the audio went before the change (the output ports' kinds),
    /// when the system said.
    public var previousRoute: [AudioPort]?
    /// `sessionInterrupted`: who deactivated the session, the raw
    /// `AVAudioSession.DeactivationContext.Source` (1 the app, 2 the system); nil when the
    /// system gave no context. `code` is then the raw `AVAudioSession.InterruptionReason`
    /// (0 another session, 2 built-in microphone muted, 3 scene backgrounded, 4 route
    /// disconnected, 5 device unauthenticated), nil when the context names no interruption.
    public var source: Int?
    /// `sessionActivated`, `sessionActivationFailed`: 0 for the first activation of a play or
    /// a resume, n for its n-th retry (`activationRetryScheduled`).
    public var attempt: Int?
    /// `sessionActivated`, `sessionActivationFailed`, `sessionInterrupted`: the session plays
    /// together with other apps' (Play with Other Apps, decision 151). Nil when it does not,
    /// and in entries written before.
    public var mixes: Bool?

    public init(
        _ event: Event, code: Int? = nil, seconds: Double? = nil, route: [AudioPort]? = nil,
        previousRoute: [AudioPort]? = nil, source: Int? = nil, attempt: Int? = nil, mixes: Bool? = nil
    ) {
        self.event = event
        self.code = code
        self.seconds = seconds
        self.route = route
        self.previousRoute = previousRoute
        self.source = source
        self.attempt = attempt
        self.mixes = mixes
    }
}

/// The kind of an audio output port (`AVAudioSession.Port`), as the diagnostics log and the
/// coordinator's resume rule need it.
public enum AudioPort: String, Sendable, Hashable, Codable, CaseIterable {
    /// The phone's own loudspeaker and earpiece.
    case speaker, receiver
    case headphones, bluetoothA2DP, bluetoothLE, bluetoothHFP, carAudio, airPlay, usbAudio, hdmi, lineOut
    /// Any port this list does not name.
    case other

    /// Heard from the phone itself.
    public var isPhone: Bool { self == .speaker || self == .receiver }
}

public struct PlaybackDiagnostic: Sendable, Equatable, Codable {
    public enum Event: String, Sendable, Hashable, Codable, CaseIterable {
        /// First observed sample advance after restarting an already-started item.
        case itemResumed
        case itemStarted, stalled, recovered, itemFinished, itemFailed, engineReset
        /// Playing, the output stopped rendering and nothing said so
        /// (`RendererEvent.outputLost`); `value` is the outputs lost in a row. The
        /// `engineReset` that follows is recorded too.
        case outputLost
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
            case .outputLost: .outputLost
            }
        }
    }

    public var event: Event
    /// A number that belongs to the event: the new rate, seconds of a stall, seconds
    /// buffered when it happened, outputs lost in a row.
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
        case pieceStored, pieceDiscarded
        /// Never written since a broken transfer keeps nothing (decision 81); it stays so
        /// that the lines of builds up to 14, which stored the kept part of a response they
        /// took for cut, still read.
        case pieceSalvaged
        /// A range was recorded as unusable for a voice (`PieceState.unusable`).
        case pieceUnusable
        /// Launch reconciliation found `count` leftovers of a killed process (ended with
        /// nothing kept).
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

// MARK: - Startup trace

/// One stage of a startup trace (design-2 §2.4): where the time goes between a Play, a seek
/// or a speed change and the first audio. A trace opens at the command, carries its id and
/// start time in the demand (`ListeningDemand.trace`), and closes at `audioStarted` (start
/// and seek), at `retuneCut` (retune), or after 30 s with `gaveUp`. Numbers and enums only.
public struct StartupDiagnostic: Sendable, Equatable, Codable {
    /// What opened the trace.
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        /// Play: a cold start, a resume, Play after Stop, the reader's open, seek and play.
        case start
        /// A seek while listening.
        case seek
        /// A speed commit or an audio-affecting voice edit while playing.
        case retune
    }

    /// The stages, in the order a start passes them (design-2 §2.4's table).
    public enum Stage: String, Sendable, Hashable, Codable, CaseIterable {
        /// The trace's start (t0): `performPlay`, `performSeek`, `performSetRate`, `performRetune`.
        case commandReceived
        /// The chapter is loaded and prepared.
        case chapterReady
        /// The first demand after t0 left the coordinator.
        case demandSent
        /// The scheduler took the demand.
        case demandReceived
        /// The seek debouncer let the demand through after its wait ...
        case debounceEnded
        /// ... or let it through at once (a start or a retune).
        case debounceSkipped
        case checkStarted
        case checkFinished
        /// The gate gave a text permit; `waitedFor` lists why it did not sooner.
        case permitGranted
        /// The request went to the provider; `characters` is the piece's length.
        case requestSent
        /// The response's head arrived.
        case responseStarted
        /// Its first audio bytes arrived.
        case firstAudioByte
        /// The scheduler announced the arriving piece to the coordinator.
        case arrivingAnnounced
        /// Build 17 (decision 83) announced a piece once it was stored whole; no longer
        /// recorded, kept so that its log lines still read.
        case storedAnnounced
        /// The first item was queued for the renderer.
        case itemQueued
        /// Audio started: closes a start or seek trace.
        case audioStarted
        /// The on-device voice spoke first.
        case localVoiceStarted
        /// A retune restarts the sentence at the new settings (decision 50): the queue is
        /// dropped and the demand goes next. (The name is kept from the lazy cut, so that
        /// stored entries still read.)
        case retuneAnchored
        /// The new audio started: closes a retune trace.
        case retuneCut
        /// 30 s passed without the closing stage.
        case gaveUp
    }

    /// `HoldReason`, flattened: why the gate held text back before `permitGranted`.
    public enum WaitReason: String, Sendable, Hashable, Codable, CaseIterable {
        case notRegistered, notNeeded, offline, waitingForCheck, checkInFlight, textInFlight
        case lossBackoff, serverBackoff, governor, downloadsPaused, cooldown, quotaSchedule, waitingForUser

        public init(_ reason: HoldReason) {
            self = switch reason {
            case .notRegistered: .notRegistered
            case .notNeeded: .notNeeded
            case .offline: .offline
            case .waitingForCheck: .waitingForCheck
            case .checkInFlight: .checkInFlight
            case .textInFlight: .textInFlight
            case .lossBackoff: .lossBackoff
            case .serverBackoff: .serverBackoff
            case .governor: .governor
            case .downloadsPaused: .downloadsPaused
            case .cooldown: .cooldown
            case .quotaSchedule: .quotaSchedule
            case .waitingForUser: .waitingForUser
            }
        }
    }

    /// The trace's id: every stage of one start carries the same.
    public var trace: UInt64
    public var kind: Kind
    public var stage: Stage
    /// Since `commandReceived`, on the coordinator's clock.
    public var milliseconds: Int
    /// The characters of the piece (`requestSent`); nil for the other stages.
    public var characters: Int?
    /// For `permitGranted`: the gate's reasons for any wait before it, in order, each once.
    public var waitedFor: [WaitReason]

    public init(
        trace: UInt64, kind: Kind, stage: Stage, milliseconds: Int, characters: Int? = nil, waitedFor: [WaitReason] = []
    ) {
        self.trace = trace
        self.kind = kind
        self.stage = stage
        self.milliseconds = milliseconds
        self.characters = characters
        self.waitedFor = waitedFor
    }

    /// The same stage with `seconds` since the trace's start, rounded to milliseconds;
    /// a negative or non-finite time counts as 0.
    public init(
        trace: UInt64, kind: Kind, stage: Stage, seconds: Double, characters: Int? = nil, waitedFor: [WaitReason] = []
    ) {
        let milliseconds = seconds.isFinite ? Int(min(max(0, seconds * 1_000), Double(Int.max / 2)).rounded()) : 0
        self.init(
            trace: trace, kind: kind, stage: stage, milliseconds: milliseconds, characters: characters,
            waitedFor: waitedFor)
    }

    /// The stage that ends a trace of `kind` (besides `gaveUp`).
    public static func closingStage(of kind: Kind) -> Stage {
        kind == .retune ? .retuneCut : .audioStarted
    }

    /// This stage ends its trace.
    public var closesTrace: Bool { stage == .gaveUp || stage == Self.closingStage(of: kind) }
}

// MARK: - App Intents

/// One App Intent that ran (requests-9): which, with which option, how it ended and how
/// long it took, from the call to the outcome (the launch included on a cold start). The
/// app records it (`ServicesProvider.perform`), so a device report shows whether Siri ran
/// an intent at all, not only what the intent moved. Enums and numbers only.
public struct IntentDiagnostic: Sendable, Equatable, Codable {
    /// The intent, named after its type (`NavigateIntent` is `navigate`). Stored by name: a
    /// new intent is a new case, never a renamed one.
    public enum Intent: String, Sendable, Hashable, Codable, CaseIterable {
        case continueListening, pausePlayback, navigate, setSleepTimer, setRate, getReadingStatus, switchVoice
        case controlPlay, controlPause, controlToggle
        case playBook, togglePlayPause, stopPlayback, seek, goToChapter, setRateValue, openBook
        case getStatus, getCurrentSentence
    }

    /// The option the intent ran with: Audiobook Move's, Speed's, Switch Voice's and Sleep
    /// Timer's, by the option's raw value (`bigStepBack` is Jump Back; `timerOff` is the
    /// timer's Off). Nil for an intent without one, and for the sleep timer with no length
    /// (the stored Siri length).
    public enum Option: String, Sendable, Hashable, Codable, CaseIterable {
        case goBack, goForward, bigStepBack, bigStepForward, lastSentence, nextSentence, repeatSentence
        case lastParagraph, nextParagraph, lastChapter, nextChapter
        case faster, slower, normal, x0_5, x0_75, x1_25, x1_5, x1_75, x2
        case primaryCloud, nextCloud, onDevice, automatic
        case fifteenMinutes, thirtyMinutes, sixtyMinutes, endOfChapter, timerOff
    }

    public enum Outcome: String, Sendable, Hashable, Codable, CaseIterable {
        /// Carried out (for a play: committed) within the deadline.
        case done
        /// It failed; `failure` says why.
        case failed
        /// PLAN 8's 5 s deadline passed first; the command still finishes in the background.
        case overdue
    }

    /// Why it failed: the app's `IntentFailure`, flattened.
    public enum Failure: String, Sendable, Hashable, Codable, CaseIterable {
        /// The facade did not launch.
        case launch
        case noBookOpen
        /// `BookTextError`.
        case unknownBook, chapterOutOfRange, textUnavailable, storage, resourceNotFound, replacementsUnfinished
        /// The audio session refused to activate; `code` is its `OSStatus`.
        case sessionActivationFailed
        /// `RendererError`; `code` is its `OSStatus` or error code.
        case graphUnavailable, engineStartFailed
        case noVoiceAvailable
        /// The chapter asked for is not in the book.
        case chapterNotFound
        /// The command waited for a chapter and a later command of the listener's took its
        /// place (`PlaybackError.gaveWay`): nothing was said about it.
        case gaveWay
    }

    public var intent: Intent
    public var option: Option?
    public var outcome: Outcome
    public var failure: Failure?
    /// A code that belongs to the failure (an `OSStatus`).
    public var code: Int?
    /// From the call to the outcome, on the app's clock.
    public var milliseconds: Int
    /// The second try of an intent that starts audio, in the foreground after the session
    /// refused to start in the background (PLAN 8).
    public var inForeground: Bool

    public init(
        _ intent: Intent, option: Option? = nil, outcome: Outcome, failure: Failure? = nil, code: Int? = nil,
        milliseconds: Int, inForeground: Bool = false
    ) {
        self.intent = intent
        self.option = option
        self.outcome = outcome
        self.failure = failure
        self.code = code
        self.milliseconds = max(0, milliseconds)
        self.inForeground = inForeground
    }
}
