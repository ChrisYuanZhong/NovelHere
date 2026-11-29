import Foundation
import TTSControl

/// What one `URLSessionTaskTransactionMetrics` of a finished task says, reduced to the
/// facts the cost table reads (PLAN 6.7 "What an attempt costs").
public struct TransactionFacts: Sendable, Hashable {
    /// `resourceFetchType == .networkLoad`. Only such a transaction is evidence. A cache
    /// lookup carries request and response dates although nothing touched the network, and
    /// a load answered by a `URLProtocol` carries none although it "succeeded".
    public var isNetworkLoad: Bool
    /// `requestStartDate != nil`.
    public var requestStarted: Bool
    /// `requestEndDate != nil`: the body was written completely.
    public var requestEnded: Bool
    /// From `requestStartDate` to `responseStartDate`, when both exist.
    public var roundTripSeconds: TimeInterval?

    public init(isNetworkLoad: Bool, requestStarted: Bool, requestEnded: Bool, roundTripSeconds: TimeInterval? = nil) {
        self.isNetworkLoad = isNetworkLoad
        self.requestStarted = requestStarted
        self.requestEnded = requestEnded
        self.roundTripSeconds = roundTripSeconds
    }
}

/// The one mapping from URLSession's task metrics to the evidence the gate is told. It
/// decides between "never sent" (free, slot refunded) and "possibly sent" (a loss of the
/// whole request), so it is defined once, here, and tested against measured metrics.
///
/// Called by `AzureTTS` for every finished text request and every check.
public enum TransportEvidence {
    /// - `requestStarted`: a network transaction has a request start.
    /// - `bodyFullySent`: a network transaction has a request end, or the request was
    ///   sent more than once (`wasResent`): then nobody knows what the first attempt
    ///   delivered, and the costly reading is taken.
    /// - `audioIsSilentOrTooShort` is left false: the provider does not decode.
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

    /// The round trip of the last network transaction that measured one: request start to
    /// response start, without connection set-up (PLAN 6.7 rule 2). Nil when no network
    /// transaction got an answer.
    public static func roundTripSeconds(_ transactions: [TransactionFacts]) -> TimeInterval? {
        transactions.last { $0.isNetworkLoad && $0.roundTripSeconds != nil }?.roundTripSeconds.map { max(0, $0) }
    }
}
