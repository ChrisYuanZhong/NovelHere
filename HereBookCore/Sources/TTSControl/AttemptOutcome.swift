import CoreModel
import Foundation

/// What URLSession reports about one finished text request. The app fills it from the
/// task's error and from `URLSessionTaskMetrics`, which arrive before the task completes
/// (PLAN 6.7 "What an attempt costs"). The error code alone is not enough: a timeout while
/// connecting sent nothing, a timeout after the body left may have been synthesized.
public struct AttemptReport: Sendable, Equatable {
    /// `URLError.Code.rawValue` (for example -1001), or nil when the task ended without error.
    public var urlErrorCode: Int?
    /// The transaction metrics show a request start (`requestStartDate != nil` of a
    /// network-load transaction; the app's mapping is `TransportEvidence` in
    /// ListeningContracts).
    public var requestStarted: Bool
    /// The body was written completely (`requestEndDate != nil` of a network-load
    /// transaction, which can also be set for a body the server never read; see
    /// `TransportEvidence`).
    public var bodyFullySent: Bool
    /// The HTTP status, when a response arrived.
    public var httpStatus: Int?
    /// Body bytes received. Not needed for the classification (the status and the error
    /// decide); carried for the diagnostics log and for sizing what a dropped response
    /// delivered.
    public var bytesReceived: Int
    /// HereBook canceled the task (a path change under rule 5, or a superseded request).
    public var canceledByUs: Bool
    /// A complete 200 whose audio is under ~0.5 s or has no sample above -50 dBFS.
    public var audioIsSilentOrTooShort: Bool
    /// A 200 that ended without an error, whose audio does not end the way a whole answer
    /// does (the decoder's verdict). It wins over `audioIsSilentOrTooShort`. Read as
    /// `startedThenDropped` (the body was cut where the transport could not see it) unless
    /// the transport saw the body end (`transportEndedBody`): then `cutAudio`.
    public var audioIsCut: Bool
    /// The transport saw the body end where the server ended it: HTTP/2 or HTTP/3, or a
    /// `Content-Length` (`SynthesisCompletion.endOfBodyUnverified` false). With no error and
    /// no cancel of ours, a cut verdict on such a body is about its audio, not the link
    /// (decision 78).
    public var transportEndedBody: Bool

    public init(
        urlErrorCode: Int? = nil,
        requestStarted: Bool,
        bodyFullySent: Bool,
        httpStatus: Int? = nil,
        bytesReceived: Int = 0,
        canceledByUs: Bool = false,
        audioIsSilentOrTooShort: Bool = false,
        audioIsCut: Bool = false,
        transportEndedBody: Bool = false
    ) {
        self.urlErrorCode = urlErrorCode
        self.requestStarted = requestStarted
        self.bodyFullySent = bodyFullySent
        self.httpStatus = httpStatus
        self.bytesReceived = bytesReceived
        self.canceledByUs = canceledByUs
        self.audioIsSilentOrTooShort = audioIsSilentOrTooShort
        self.audioIsCut = audioIsCut
        self.transportEndedBody = transportEndedBody
    }
}

/// Why a request never left the device.
public enum NeverSentCause: Sendable, Hashable, CaseIterable {
    /// -1009: no path, or Low Data Mode / Wi-Fi-only refused the request locally.
    case noPath
    /// -1003, -1006: the host name did not resolve.
    case dns
    /// -1004, -1018, -1019, -1020, or a failure before the request started (this includes
    /// a -1001 timeout while connecting).
    case connection
    /// -1200 ... -1206: TLS or certificate failure (captive portal, interception, wrong
    /// clock, or a wrong host in the config).
    case tls
    /// -1000, -1002, -1022: malformed or unsupported URL, App Transport Security refusal.
    case policy
    /// Canceled before it started.
    case canceled
}

/// One row of the table "What an attempt costs" (PLAN 6.7).
public enum AttemptOutcome: Sendable, Equatable {
    /// Nothing left the device. Free; the limiter slot is refunded; no back-off.
    case neverSent(NeverSentCause)
    /// The request started but the body was not completely written. Free in characters;
    /// the slot is kept.
    case notFullySent
    /// A status other than 2xx arrived. Free in characters; the slot is kept.
    case httpStatus(Int)
    /// The body was fully written, then a timeout, a lost connection or our own cancel,
    /// with no response. Assumed counted in full: a loss of the whole request.
    case possiblySent
    /// 200 received, then the stream ended early. Assumed counted in full: a loss for the
    /// sentences that were not recovered (the caller says how much was kept).
    case startedThenDropped
    /// 200, and the transport saw the whole body arrive (`AttemptReport.transportEndedBody`,
    /// no error, no cancel of ours), but its audio does not end the way a whole answer does
    /// (decision 78). A verdict on the content, not on the link: counted and used (the
    /// characters were received), no back-off. What the audio confirms is kept, the
    /// sentences after it are asked for again in the next piece of normal size, and a
    /// sentence judged so a second time is left to the next voice (`Listening`'s
    /// `CutSentences`).
    case cutAudio
    /// 200 and complete, but silent or far too short. Counted in full (documented): a
    /// loss, and the text is never re-sent to the same voice.
    case silentAudio
    /// 200, complete, audible.
    case complete
}

/// What an outcome means for characters, the limiter slot and the back-off.
public struct AttemptCost: Sendable, Equatable {
    public enum Characters: Sendable, Equatable {
        /// Not counted: the reservation is released.
        case none
        /// The whole request is counted and lost.
        case wholeRequestLost
        /// Counted in full; lost for the part whose audio was not kept.
        case unreceivedPartLost
        /// Counted and used.
        case used
    }

    enum Backoff: Sendable, Equatable {
        /// No wait is attached to the outcome itself (a check is still needed where rule 2
        /// says so).
        case none
        /// Rule 4 (size ceiling, loss gap) and rule 6 (waste governor) apply.
        case loss
        /// Rule 6 only: the link delivered the response, so rule 4 does not apply.
        case wasteOnly
        /// The state the status leads to decides (rate limit, quota, key, server trouble,
        /// piece error).
        case byStatus
    }

    public var characters: Characters
    /// True only when the request was never sent (PLAN 6.5).
    public var refundsLimiterSlot: Bool
    var backoff: Backoff
}

/// Pure classification of a finished text request (PLAN 6.7 "What an attempt costs").
public enum AttemptClassifier {
    /// Error codes after which nothing can have been sent, whatever else is known.
    static let neverSentCauses: [Int: NeverSentCause] = [
        -1009: .noPath,
        -1003: .dns, -1006: .dns,
        -1004: .connection, -1018: .connection, -1019: .connection, -1020: .connection,
        -1200: .tls, -1201: .tls, -1202: .tls, -1203: .tls, -1204: .tls, -1205: .tls, -1206: .tls,
        -1000: .policy, -1002: .policy, -1022: .policy,
    ]

    /// The metrics decide first, the code second:
    /// 1. A status arrived: a non-2xx status is `httpStatus`; a 2xx that then failed is
    ///    `startedThenDropped`; a 2xx whose audio was cut (`audioIsCut`) is `cutAudio` when
    ///    the transport saw its body end (`transportEndedBody`), else `startedThenDropped`;
    ///    a complete 2xx is `silentAudio` or `complete`.
    /// 2. No status, body fully written: `possiblySent`, whatever the code says (the client
    ///    cannot tell whether the server received it).
    /// 3. No status, the request never started or the code is one that precedes sending
    ///    (no path, DNS, connection, TLS, policy): `neverSent`.
    /// 4. Otherwise the request started and the body was cut: `notFullySent`.
    public static func classify(_ report: AttemptReport) -> AttemptOutcome {
        let failed = report.urlErrorCode != nil || report.canceledByUs
        if let status = report.httpStatus {
            guard (200..<300).contains(status) else { return .httpStatus(status) }
            if failed { return .startedThenDropped }
            if report.audioIsCut { return report.transportEndedBody ? .cutAudio : .startedThenDropped }
            return report.audioIsSilentOrTooShort ? .silentAudio : .complete
        }
        if report.bodyFullySent { return .possiblySent }
        if let code = report.urlErrorCode, let cause = neverSentCauses[code] {
            return .neverSent(cause)
        }
        if !report.requestStarted {
            return .neverSent(report.canceledByUs || report.urlErrorCode == -999 ? .canceled : .connection)
        }
        return .notFullySent
    }

    public static func cost(of outcome: AttemptOutcome) -> AttemptCost {
        switch outcome {
        case .neverSent:
            AttemptCost(characters: .none, refundsLimiterSlot: true, backoff: .none)
        case .notFullySent:
            AttemptCost(characters: .none, refundsLimiterSlot: false, backoff: .none)
        case .httpStatus:
            AttemptCost(characters: .none, refundsLimiterSlot: false, backoff: .byStatus)
        case .possiblySent:
            AttemptCost(characters: .wholeRequestLost, refundsLimiterSlot: false, backoff: .loss)
        case .startedThenDropped:
            AttemptCost(characters: .unreceivedPartLost, refundsLimiterSlot: false, backoff: .loss)
        case .cutAudio:
            AttemptCost(characters: .used, refundsLimiterSlot: false, backoff: .none)
        case .silentAudio:
            AttemptCost(characters: .wholeRequestLost, refundsLimiterSlot: false, backoff: .wasteOnly)
        case .complete:
            AttemptCost(characters: .used, refundsLimiterSlot: false, backoff: .none)
        }
    }
}

/// What the server said beyond the status, for 429 and 403 answers.
public struct ServerHints: Sendable, Equatable {
    /// `Retry-After`, or a wait stated in the body, in seconds.
    public var retryAfter: TimeInterval?
    /// The body mentions quota.
    public var bodyMentionsQuota: Bool
    /// A replenish time stated in the body ("replenished in d.hh:mm:ss"), in seconds from now.
    public var replenishAfter: TimeInterval?

    public init(retryAfter: TimeInterval? = nil, bodyMentionsQuota: Bool = false, replenishAfter: TimeInterval? = nil) {
        self.retryAfter = retryAfter
        self.bodyMentionsQuota = bodyMentionsQuota
        self.replenishAfter = replenishAfter
    }

    public static let none = ServerHints()
}

/// The result of one text request, as reported back to `CloudGate.finishText`.
public struct TextResult: Sendable, Equatable {
    public var outcome: AttemptOutcome
    public var hints: ServerHints
    /// `startedThenDropped`: counted characters of the sentences whose audio was kept
    /// (the received part, aligned up to its last high-confidence sentence boundary).
    public var keptCounted: Int
    /// `startedThenDropped`: characters of text the response delivered before it stopped.
    /// Rule 3: the next piece is no larger than this.
    public var deliveredCharacters: Int
    /// `complete`, `cutAudio`: the response arrived faster than playback consumes it. Only
    /// then is a success "clean" (rule 4).
    public var deliveredFasterThanPlayback: Bool
    /// The request was canceled under rule 5 because its network went away. It counts for
    /// rule 6 but not as a consecutive loss for rule 4.
    public var canceledBecauseNetworkWentAway: Bool

    public init(
        outcome: AttemptOutcome,
        hints: ServerHints = .none,
        keptCounted: Int = 0,
        deliveredCharacters: Int = 0,
        deliveredFasterThanPlayback: Bool = true,
        canceledBecauseNetworkWentAway: Bool = false
    ) {
        self.outcome = outcome
        self.hints = hints
        self.keptCounted = keptCounted
        self.deliveredCharacters = deliveredCharacters
        self.deliveredFasterThanPlayback = deliveredFasterThanPlayback
        self.canceledBecauseNetworkWentAway = canceledBecauseNetworkWentAway
    }

    /// 200, complete, audible.
    public static func complete(fasterThanPlayback: Bool = true) -> TextResult {
        TextResult(outcome: .complete, deliveredFasterThanPlayback: fasterThanPlayback)
    }

    public static func neverSent(_ cause: NeverSentCause) -> TextResult {
        TextResult(outcome: .neverSent(cause))
    }

    public static let notFullySent = TextResult(outcome: .notFullySent)

    public static func possiblySent(canceledBecauseNetworkWentAway: Bool = false) -> TextResult {
        TextResult(outcome: .possiblySent, canceledBecauseNetworkWentAway: canceledBecauseNetworkWentAway)
    }

    public static func dropped(keptCounted: Int, deliveredCharacters: Int, canceledBecauseNetworkWentAway: Bool = false) -> TextResult {
        TextResult(
            outcome: .startedThenDropped, keptCounted: keptCounted, deliveredCharacters: deliveredCharacters,
            canceledBecauseNetworkWentAway: canceledBecauseNetworkWentAway)
    }

    public static let silentAudio = TextResult(outcome: .silentAudio)

    /// 200, the whole body arrived, and its audio ends cut (decision 78): the link
    /// delivered, as for `complete`.
    public static func cutAudio(fasterThanPlayback: Bool = true) -> TextResult {
        TextResult(outcome: .cutAudio, deliveredFasterThanPlayback: fasterThanPlayback)
    }

    public static func http(_ status: Int, hints: ServerHints = .none) -> TextResult {
        TextResult(outcome: .httpStatus(status), hints: hints)
    }
}

/// PLAN 6.7 "piece error": a 400 or 415 for one piece is re-sanitized and retried once,
/// then the range goes to the next config so the queue is never blocked.
public enum PieceErrorPolicy {
    public static let resanitizedRetries = 1

    public enum Decision: Sendable, Equatable {
        case resanitizeAndRetry
        /// Mark the range for the next config (or the on-device voice).
        case handToNextConfig
    }

    /// - Parameter rejections: how often this piece was answered with 400 or 415 so far,
    ///   counting the latest answer.
    public static func decision(rejections: Int) -> Decision {
        rejections <= resanitizedRetries ? .resanitizeAndRetry : .handToNextConfig
    }
}
