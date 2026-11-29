import Foundation
import ListeningContracts

/// What one URLSession task reports, in the order URLSession reports it: the response head
/// (at most once) or a refused authentication challenge, body data, the metrics, the end.
/// Implemented by `SynthesisTransfer` and `ProbeTransfer`; called by `SessionEventRouter`
/// on the registry's serial callback queue, so the calls for one task never overlap.
protocol TaskEvents: Sendable {
    func responseArrived(_ response: HTTPURLResponse)
    /// The answer demanded credentials and was refused (`SessionEventRouter`): the task
    /// ends here, and URLSession will report it as cancelled. `answer` is the response
    /// that carried the demand, which URLSession reports in no other way.
    func challengeRefused(answer: HTTPURLResponse?)
    func dataArrived(_ data: Data)
    /// Always before `completed`.
    func metricsCollected(_ transactions: [TransactionFacts])
    func completed(error: (any Error)?)
}
