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
    /// A 2xx whose transfer ended clean and whose body is not audio of the requested format
    /// (decision 81: the decoder's format check, a fact, never a measurement of the sound):
    /// no frame, frames the decoder refused, or bytes outside the frames.
    public var audioIsInvalid: Bool

    public init(
        urlErrorCode: Int? = nil,
        requestStarted: Bool,
        bodyFullySent: Bool,
        httpStatus: Int? = nil,
        bytesReceived: Int = 0,
        canceledByUs: Bool = false,
        audioIsInvalid: Bool = false
    ) {
        self.urlErrorCode = urlErrorCode
        self.requestStarted = requestStarted
        self.bodyFullySent = bodyFullySent
        self.httpStatus = httpStatus
        self.bytesReceived = bytesReceived
        self.canceledByUs = canceledByUs
        self.audioIsInvalid = audioIsInvalid
    }

    /// The transfer ended with an error or our own cancel: whatever arrived is not a whole
    /// answer (decision 81). One that ended without either ended where the sender ended it.
    public var transferBroke: Bool { urlErrorCode != nil || canceledByUs }
}

/// Why a request never left the device.
public enum NeverSentCause: Sendable, Hashable, CaseIterable {
    /// -1009: no path, or Low Data Mode / Wi-Fi-only refused the request locally.
    case noPath
    /// -1003, -1006: the host name did not resolve.
    case dns
    /// -1004, -1018, -1019, -1020, -1200, or a failure before the request started (this
    /// includes a -1001 timeout while connecting). -1200 (`secureConnectionFailed`) is a
    /// handshake that did not complete, which a weak signal causes as readily as a server
    /// that speaks no TLS: network trouble, never a reason to try the next voice.
    case connection
    /// -1201 ... -1206: a certificate failure (captive portal, interception, wrong clock,
    /// or a wrong host in the config).
    case tls
    /// A 2xx answer that is not audio (`SynthesisCompletion.responseIsNotAudio`): a page
    /// of a captive portal or a proxy, not the provider's answer. Network trouble on every
    /// config, also on one that has never worked: it never walks the list.
    case intercepted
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
    /// 200 received, then the transfer ended with an error (or our own cancel). Assumed
    /// counted in full: a loss of the whole request, since nothing of a broken transfer is
    /// kept (decision 81).
    case startedThenDropped
    /// 200, the transfer ended clean, and its body is not audio of the requested format
    /// (decision 81, `AttemptReport.audioIsInvalid`): the provider's error, handled as an
    /// answer the service does not document. Not a link loss. Assumed counted in full and
    /// lost (the service answered 200).
    case invalidAudio
    /// 200, and the transfer ended clean with valid audio: whole, however it sounds
    /// (decision 81).
    case complete
}

/// What an outcome means for characters, the limiter slot and the back-off.
public struct AttemptCost: Sendable, Equatable {
    public enum Characters: Sendable, Equatable {
        /// Not counted: the reservation is released.
        case none
        /// The whole request is counted and lost.
        case wholeRequestLost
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
    static let neverSentCauses: [URLError.Code: NeverSentCause] = [
        .notConnectedToInternet: .noPath,
        .cannotFindHost: .dns, .dnsLookupFailed: .dns,
        .cannotConnectToHost: .connection, .internationalRoamingOff: .connection, .callIsActive: .connection,
        .dataNotAllowed: .connection,
        .secureConnectionFailed: .connection,
        .serverCertificateHasBadDate: .tls, .serverCertificateUntrusted: .tls,
        .serverCertificateHasUnknownRoot: .tls, .serverCertificateNotYetValid: .tls,
        .clientCertificateRejected: .tls, .clientCertificateRequired: .tls,
        .badURL: .policy, .unsupportedURL: .policy, .appTransportSecurityRequiresSecureConnection: .policy,
    ]

    /// The metrics decide first, the code second:
    /// 1. A status arrived: a non-2xx status is `httpStatus`; a 2xx whose transfer then
    ///    failed (an error, or our cancel) is `startedThenDropped`; a 2xx that ended clean is
    ///    `complete`, or `invalidAudio` when its body is not audio (decision 81).
    /// 2. No status, body fully written: `possiblySent`, whatever the code says (the client
    ///    cannot tell whether the server received it).
    /// 3. No status, the request never started or the code is one that precedes sending
    ///    (no path, DNS, connection, TLS handshake, certificate, policy): `neverSent`.
    /// 4. Otherwise the request started and the body was cut: `notFullySent`.
    public static func classify(_ report: AttemptReport) -> AttemptOutcome {
        if let status = report.httpStatus {
            guard (200..<300).contains(status) else { return .httpStatus(status) }
            if report.transferBroke { return .startedThenDropped }
            return report.audioIsInvalid ? .invalidAudio : .complete
        }
        if report.bodyFullySent { return .possiblySent }
        if let code = report.urlErrorCode, let cause = neverSentCauses[URLError.Code(rawValue: code)] {
            return .neverSent(cause)
        }
        if !report.requestStarted {
            let isCanceled = report.canceledByUs || report.urlErrorCode == URLError.Code.cancelled.rawValue
            return .neverSent(isCanceled ? .canceled : .connection)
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
            AttemptCost(characters: .wholeRequestLost, refundsLimiterSlot: false, backoff: .loss)
        case .invalidAudio:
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
    /// `startedThenDropped`: characters of text the response delivered before it stopped.
    /// Rule 3: the next piece is no larger than this.
    public var deliveredCharacters: Int
    /// `complete`: the response arrived faster than playback consumes it. Only then is a
    /// success "clean" (rule 4).
    public var deliveredFasterThanPlayback: Bool
    /// The request was canceled under rule 5 because its network went away. It counts for
    /// rule 6 but not as a consecutive loss for rule 4.
    public var canceledBecauseNetworkWentAway: Bool

    public init(
        outcome: AttemptOutcome,
        hints: ServerHints = .none,
        deliveredCharacters: Int = 0,
        deliveredFasterThanPlayback: Bool = true,
        canceledBecauseNetworkWentAway: Bool = false
    ) {
        self.outcome = outcome
        self.hints = hints
        self.deliveredCharacters = deliveredCharacters
        self.deliveredFasterThanPlayback = deliveredFasterThanPlayback
        self.canceledBecauseNetworkWentAway = canceledBecauseNetworkWentAway
    }

    /// 200, whole (the transfer ended clean), valid audio.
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

    public static func dropped(deliveredCharacters: Int, canceledBecauseNetworkWentAway: Bool = false) -> TextResult {
        TextResult(
            outcome: .startedThenDropped, deliveredCharacters: deliveredCharacters,
            canceledBecauseNetworkWentAway: canceledBecauseNetworkWentAway)
    }

    public static let invalidAudio = TextResult(outcome: .invalidAudio)

    public static func http(_ status: Int, hints: ServerHints = .none) -> TextResult {
        TextResult(outcome: .httpStatus(status), hints: hints)
    }
}

/// PLAN 6.7 "piece error": an answer the service does not document, or a 200 whose body
/// is not audio (decision 81), on a config that has worked. Asked once more, then the range
/// is read by the on-device voice so the queue is never blocked. It never goes to the next
/// server voice: the voice is neither misconfigured nor out of service by its own word
/// (owner, 2026-12-08). A 400 or 415 is no piece error: it is the voice's settings
/// (`configError`, at the first one).
public enum PieceErrorPolicy {
    public static let retries = 1

    public enum Decision: Sendable, Equatable {
        case retry
        /// The range is read by the on-device voice (for this process).
        case handToOnDeviceVoice
    }

    /// - Parameter rejections: how often this piece got a piece error so far (an
    ///   undocumented status, or a 200 whose body is not audio), counting the latest answer.
    public static func decision(rejections: Int) -> Decision {
        rejections <= retries ? .retry : .handToOnDeviceVoice
    }
}
