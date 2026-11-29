import Foundation
import TTSControl

/// The protocol a network transaction spoke, from
/// `URLSessionTaskTransactionMetrics.networkProtocolName`. A closed enum so that the
/// diagnostics log can carry it (no `String` in a payload, see `DiagnosticEvent`).
public enum NetworkProtocol: String, Sendable, Hashable, Codable, CaseIterable {
    /// "http/1.0", "http/1.1".
    case http1
    case h2
    /// "h3" and its drafts ("h3-29").
    case h3
    /// Any other name ("spdy/3.1").
    case other

    /// Nil when the metrics name no protocol.
    public init?(protocolName: String?) {
        guard let name = protocolName?.lowercased() else { return nil }
        self = if name.hasPrefix("http/1.") {
            .http1
        } else if name == "h2" {
            .h2
        } else if name == "h3" || name.hasPrefix("h3-") {
            .h3
        } else {
            .other
        }
    }

    /// The framing of the protocol marks the end of every body, so URLSession reports a
    /// body that stopped early as an error. HTTP/1.x does that only with `Content-Length`.
    public var marksTheEndOfABody: Bool { self == .h2 || self == .h3 }
}

/// What one `URLSessionTaskTransactionMetrics` of a finished task says, reduced to the
/// facts the cost table reads (PLAN 6.7 "What an attempt costs") and the diagnostics log
/// shows.
public struct TransactionFacts: Sendable, Hashable {
    /// `resourceFetchType == .networkLoad`. Only such a transaction is evidence. A cache
    /// lookup carries request and response dates although nothing touched the network, and
    /// a load answered by a `URLProtocol` carries none although it "succeeded".
    public var isNetworkLoad: Bool
    /// `requestStartDate != nil`.
    public var requestStarted: Bool
    /// `requestEndDate != nil`: URLSession finished writing the body. That is not proof
    /// that it reached the server: when the server resets the connection in the middle of
    /// the body, or a reused keep-alive connection was closed by the other side without a
    /// word, the date is set in about half the runs although nothing was read (measured
    /// on loopback HTTP/1.1, AzureTTS's tests). The mapping then errs to the costly side,
    /// `possiblySent`.
    public var requestEnded: Bool
    /// From `requestStartDate` to `responseStartDate`, when both exist.
    public var roundTripSeconds: TimeInterval?
    /// `isReusedConnection`: the request went out on a connection an earlier task opened.
    public var reusedConnection: Bool
    /// `networkProtocolName`; nil when the metrics name none.
    public var networkProtocol: NetworkProtocol?

    public init(
        isNetworkLoad: Bool, requestStarted: Bool, requestEnded: Bool, roundTripSeconds: TimeInterval? = nil,
        reusedConnection: Bool = false, networkProtocol: NetworkProtocol? = nil
    ) {
        self.isNetworkLoad = isNetworkLoad
        self.requestStarted = requestStarted
        self.requestEnded = requestEnded
        self.roundTripSeconds = roundTripSeconds
        self.reusedConnection = reusedConnection
        self.networkProtocol = networkProtocol
    }
}

/// The one mapping from URLSession's task metrics to the evidence the gate is told. It
/// decides between "never sent" (free, slot refunded) and "possibly sent" (a loss of the
/// whole request), so it is defined once, here, and tested against measured metrics.
///
/// Called by `AzureTTS` for every finished text request and every check.
public enum TransportEvidence {
    /// - `requestStarted`: a network transaction has a request start.
    /// - `bodyFullySent`: a network transaction has a request end (with the caveat of
    ///   `TransactionFacts.requestEnded`), or the request was sent more than once
    ///   (`wasResent`): then nobody knows what the first attempt delivered, and the costly
    ///   reading is taken.
    /// - `audioIsSilentOrTooShort` and `audioIsCut` are left false: the provider does not
    ///   decode.
    public static func report(
        transactions: [TransactionFacts], urlErrorCode: Int?, httpStatus: Int?, bytesReceived: Int, cancelledByUs: Bool
    ) -> AttemptReport {
        let started = transactions.filter { $0.isNetworkLoad && $0.requestStarted }
        return AttemptReport(
            urlErrorCode: urlErrorCode,
            requestStarted: !started.isEmpty,
            bodyFullySent: started.contains(where: \.requestEnded) || started.count > 1,
            httpStatus: httpStatus,
            bytesReceived: bytesReceived,
            cancelledByUs: cancelledByUs)
    }

    /// More than one network transaction started the request: CFNetwork sent the POST
    /// again by itself, which PLAN 6.7 rule 5 says must not happen. Recorded when seen.
    public static func wasResent(_ transactions: [TransactionFacts]) -> Bool {
        transactions.count { $0.isNetworkLoad && $0.requestStarted } > 1
    }

    /// The last network transaction that started the request: the one whose connection
    /// and protocol the answer came over. Nil when none did.
    public static func lastAttempt(_ transactions: [TransactionFacts]) -> TransactionFacts? {
        transactions.last { $0.isNetworkLoad && $0.requestStarted }
    }

    /// Nothing at the transport level proves that a 2xx audio answer which ended without
    /// an error ended where the server meant it to: the answer had no `Content-Length`,
    /// and its protocol does not mark the end of a body (`NetworkProtocol.marksTheEndOfABody`;
    /// an unnamed protocol is not trusted to). Azure sends no `Content-Length` (measured),
    /// so on HTTP/1.1 its body is chunked, and URLSession reports a chunked body that lost
    /// its last chunk as a success (measured, AzureTTS's tests). The audio is then the only
    /// judge (`ReceivedAudioVerdict`), as it is for every answer.
    public static func endOfBodyUnverified(protocol networkProtocol: NetworkProtocol?, hasContentLength: Bool) -> Bool {
        !hasContentLength && networkProtocol?.marksTheEndOfABody != true
    }

    /// The round trip of the last network transaction that measured one: request start to
    /// response start, without connection set-up (PLAN 6.7 rule 2). Nil when no network
    /// transaction got an answer.
    public static func roundTripSeconds(_ transactions: [TransactionFacts]) -> TimeInterval? {
        transactions.last { $0.isNetworkLoad && $0.roundTripSeconds != nil }?.roundTripSeconds.map { max(0, $0) }
    }
}
