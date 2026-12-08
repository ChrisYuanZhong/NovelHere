import CoreModel
import Foundation
import TTSControl

/// One free reachability check (PLAN 6.7 rule 2): an HTTPS GET to the config's own host
/// with no key and no text.
public struct ProbeRequest: Sendable, Hashable {
    /// The host to ask and the session to ask it on: the one the text request after a
    /// passed check will use.
    public var session: SessionKey
    /// Time the check may spend connecting (DNS, TCP, TLS): 8 s.
    public var connectTimeoutSeconds: TimeInterval
    /// Time it may wait for the answer on an open connection: 3 s.
    public var answerTimeoutSeconds: TimeInterval

    public init(
        session: SessionKey,
        connectTimeoutSeconds: TimeInterval = RetryDefaults.checkConnectTimeoutSeconds,
        answerTimeoutSeconds: TimeInterval = RetryDefaults.checkAnswerTimeoutSeconds
    ) {
        self.session = session
        self.connectTimeoutSeconds = connectTimeoutSeconds
        self.answerTimeoutSeconds = answerTimeoutSeconds
    }

    /// The one time limit a check runs under, measured from the moment its task is
    /// resumed: the two budgets added (11 s). URLSession reports no "connected" moment
    /// while a task runs, so "8 s to connect, then 3 s for the answer" cannot be enforced
    /// as two limits; the sum never fails a check that the two would have passed.
    public var deadlineSeconds: TimeInterval { connectTimeoutSeconds + answerTimeoutSeconds }

    /// The check a `CheckPermit` of the gate allows.
    public init(_ permit: CheckPermit) {
        self.init(
            session: SessionKey(host: permit.host, session: permit.session),
            connectTimeoutSeconds: permit.connectTimeoutSeconds,
            answerTimeoutSeconds: permit.answerTimeoutSeconds)
    }
}

/// What a check came back with: `check` goes to `CloudGate.finishCheck` unchanged, the rest
/// is for the diagnostics log and the UI.
public struct ProbeResult: Sendable, Equatable {
    public var check: CheckResult
    /// `URLError.Code.rawValue` when the check failed in transport.
    public var urlErrorCode: Int?
    /// Why the system refused the check, when it says so.
    public var unavailableReason: NetworkUnavailableReason?

    public init(check: CheckResult, urlErrorCode: Int? = nil, unavailableReason: NetworkUnavailableReason? = nil) {
        self.check = check
        self.urlErrorCode = urlErrorCode
        self.unavailableReason = unavailableReason
    }

    /// Any HTTP answer over valid TLS, whatever the status (expected: 401, empty body).
    ///
    /// - Parameter roundTripSeconds: `TransportEvidence.roundTripSeconds` of the task's
    ///   metrics: request start to response start of the network transaction, so connection
    ///   set-up is not part of it.
    public static func answered(status: Int, roundTripSeconds: TimeInterval) -> ProbeResult {
        ProbeResult(check: .answered(status: status, roundTripSeconds: max(0, roundTripSeconds)))
    }

    /// A check that failed in transport, sorted the way `CheckResult` wants it:
    /// -1009 is "no path", the certificate codes a certificate failure, the URL and App
    /// Transport Security codes a refusal by policy, everything else (timeouts, DNS,
    /// connection failures, a TLS handshake that did not complete, a canceled check) no
    /// answer. -1200 (`secureConnectionFailed`) is no certificate failure: a weak signal
    /// breaks a handshake as readily as a server that speaks no TLS, so it is network
    /// trouble and never marks a config that has not worked yet as misconfigured.
    public static func failed(urlErrorCode: Int, unavailableReason: NetworkUnavailableReason? = nil) -> ProbeResult {
        let check: CheckResult = switch URLError.Code(rawValue: urlErrorCode) {
        case .notConnectedToInternet: .noPath
        // Certificates: -1206 ... -1201.
        case .clientCertificateRequired, .clientCertificateRejected, .serverCertificateNotYetValid,
             .serverCertificateHasUnknownRoot, .serverCertificateUntrusted, .serverCertificateHasBadDate:
            .certificateFailure
        case .badURL, .unsupportedURL, .appTransportSecurityRequiresSecureConnection: .refusedByPolicy
        default: .noAnswer
        }
        return ProbeResult(check: check, urlErrorCode: urlErrorCode, unavailableReason: unavailableReason)
    }
}

/// Runs reachability checks.
///
/// Implemented by `AzureTTS` (for Azure the path is `/cognitiveservices/voices/list`) and by
/// scripted fakes. Called by `Listening`'s scheduler after `CloudGate.beginCheck`; the
/// result's `check` is handed to `CloudGate.finishCheck`.
///
/// Invariants:
/// - The request is a GET (not HEAD) with no subscription key, no cookie and no body, on
///   the URLSession of `request.session`, created if it does not exist yet.
/// - It always returns and never throws: every failure is a `ProbeResult`. It returns no
///   later than `request.deadlineSeconds` after its task was resumed: the provider's own
///   timer cancels the task then and the check is `failed` with -1001. A check that times
///   out does not tear down or retire its session.
/// - A check for a generation older than the newest one seen for the host is not run
///   (`SessionKey`): it returns `failed` with -999.
/// - The check carries no `NetworkAllowance` and is never answered from a cache. It proves
///   the connection of the text request after it only when that request's allowance is
///   `NetworkAllowance.unrestricted`: a restricted request opens a connection of its own
///   (see `SessionKey`).
/// - The check takes no limiter slot and nothing is counted for it.
/// - Canceling the calling task cancels the check, which then returns `failed` with -999.
public protocol ReachabilityProbing: Sendable {
    func probe(_ request: ProbeRequest) async -> ProbeResult
}
