import Foundation
import ListeningContracts

extension TransactionFacts {
    /// The facts of one transaction as URLSession measured it. This is the only place that
    /// reads `URLSessionTaskTransactionMetrics`; what the facts mean is decided by
    /// `TransportEvidence`.
    init(measured metrics: URLSessionTaskTransactionMetrics) {
        let roundTrip: TimeInterval? = if let sent = metrics.requestStartDate, let answered = metrics.responseStartDate {
            answered.timeIntervalSince(sent)
        } else {
            nil
        }
        self.init(
            isNetworkLoad: metrics.resourceFetchType == .networkLoad,
            requestStarted: metrics.requestStartDate != nil,
            requestEnded: metrics.requestEndDate != nil,
            roundTripSeconds: roundTrip,
            reusedConnection: metrics.isReusedConnection,
            networkProtocol: NetworkProtocol(protocolName: metrics.networkProtocolName))
    }
}

/// What the error of a finished task says, in the terms the contracts use.
enum TransportFailure {
    /// `URLError.Code.rawValue`; -1 (unknown) for an error that is not a URL error; nil
    /// when the task ended without one.
    static func urlErrorCode(of error: (any Error)?) -> Int? {
        guard let error else { return nil }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain ? nsError.code : URLError.Code.unknown.rawValue
    }

    /// The code of a task that may have ended because its authentication challenge was
    /// refused. URLSession reports that ending as cancelled (-999), which the cost table
    /// reads as HereBook's own cancel. It is none: when the answer that carried the
    /// challenge is the response (`answered`), the request ended with that status and
    /// without an error; when there is none, a sign-in was demanded before any answer
    /// (-1013). Every other ending keeps its code.
    static func urlErrorCode(of error: (any Error)?, challengeRefused: Bool, answered: Bool) -> Int? {
        let code = urlErrorCode(of: error)
        guard challengeRefused, code == URLError.Code.cancelled.rawValue else { return code }
        return answered ? nil : URLError.Code.userAuthenticationRequired.rawValue
    }

    /// Why the system refused the request, when it says so: the request's own
    /// `NetworkAllowance` kept it off the only network there was.
    static func unavailableReason(of error: (any Error)?) -> NetworkUnavailableReason? {
        switch (error as? URLError)?.networkUnavailableReason {
        case .cellular: .requestForbidsCellular
        case .expensive: .requestForbidsExpensive
        // Ultra-constrained (26.1) is the same refusal one step further down.
        case .constrained, .ultraConstrained: .requestForbidsConstrained
        default: nil
        }
    }
}
