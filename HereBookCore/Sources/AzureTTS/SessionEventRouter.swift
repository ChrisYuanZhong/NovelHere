import Foundation
import ListeningContracts
import Synchronization

/// The delegate of one URLSession: hands each task's callbacks to that task's `TaskEvents`,
/// refuses redirects and refuses to answer authentication challenges. Created by
/// `SessionRegistry`, one per session; URLSession keeps it until the session is
/// invalidated, and it keeps a task's handler until the task is over, which is what keeps a
/// running transfer alive when nobody else holds it.
final class SessionEventRouter: NSObject, URLSessionDataDelegate {
    private let handlers = Mutex<[Int: any TaskEvents]>([:])
    private let metricsObserver: (@Sendable (URLSessionTaskMetrics) -> Void)?

    /// - Parameter metricsObserver: for this package's tests: gets the metrics of every
    ///   finished task as URLSession delivered them.
    init(metricsObserver: (@Sendable (URLSessionTaskMetrics) -> Void)?) {
        self.metricsObserver = metricsObserver
    }

    /// Before the task is resumed.
    func register(_ handler: any TaskEvents, for task: URLSessionTask) {
        handlers.withLock { $0[task.taskIdentifier] = handler }
    }

    private func handler(for task: URLSessionTask) -> (any TaskEvents)? {
        handlers.withLock { $0[task.taskIdentifier] }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        if let response = response as? HTTPURLResponse {
            handler(for: dataTask)?.responseArrived(response)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        handler(for: dataTask)?.dataArrived(data)
    }

    /// A request is never sent to another place than the one it was built for: the 3xx
    /// answer itself becomes the response.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    /// A request is sent once (PLAN 6.7 rule 5). Left to its default handling, URLSession
    /// answers a 401 that carries a Basic, Digest, NTLM or Negotiate challenge (an
    /// authenticating gateway or proxy in the service's place) by sending the whole
    /// request again, key and text included, and reports one 401 (measured). The service
    /// itself takes the key in a header and never asks this way, so every such challenge
    /// is refused: the answer that carried it becomes the response, and the task ends.
    /// Checking the server's certificate stays with the system.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        switch challenge.protectionSpace.authenticationMethod {
        case NSURLAuthenticationMethodServerTrust, NSURLAuthenticationMethodClientCertificate:
            completionHandler(.performDefaultHandling, nil)
        default:
            handler(for: task)?.challengeRefused(answer: challenge.failureResponse as? HTTPURLResponse)
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        metricsObserver?(metrics)
        handler(for: task)?.metricsCollected(metrics.transactionMetrics.map(TransactionFacts.init(measured:)))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let handler = handlers.withLock { $0.removeValue(forKey: task.taskIdentifier) }
        handler?.completed(error: error)
    }
}
