import Foundation
import ListeningContracts
import Synchronization
import TTSControl

/// The URLSessions of the cloud voice: one per host and session generation (PLAN 6.7 rules
/// 2 and 5; `SessionKey`). Owned by `AzureSpeechClient`, which creates every task through it.
///
/// - The first use of a higher generation for a host retires that host's older session with
///   `finishTasksAndInvalidate`: its running responses finish, it takes no new task.
/// - A key older than the newest one seen for its host gets no task: a task created on an
///   invalidated session raises an Objective-C exception. Looking up the session and
///   creating the task therefore happen under one lock.
/// - Every session reports on one serial queue, so the events of a request are in order and
///   never overlap.
final class SessionRegistry: Sendable {
    private struct Live {
        let generation: UInt64
        let session: URLSession
        let router: SessionEventRouter
    }

    private let live = Mutex<[HostKey: Live]>([:])
    private let metricsObserver: (@Sendable (URLSessionTaskMetrics) -> Void)?

    /// - Parameter metricsObserver: for this package's tests (`SessionEventRouter`).
    init(metricsObserver: (@Sendable (URLSessionTaskMetrics) -> Void)?) {
        self.metricsObserver = metricsObserver
    }

    /// Where every delegate callback, and every event a receiver gets, runs.
    let callbackQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "NovelHere.AzureTTS.callbacks"
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    /// A task on the session of `key`, not yet resumed, reporting to `events`; nil when
    /// `key` is older than the newest generation seen for its host.
    func makeTask(with request: URLRequest, on key: SessionKey, events: any TaskEvents) -> URLSessionDataTask? {
        let (task, retired): (URLSessionDataTask?, URLSession?) = live.withLock { live in
            var retired: URLSession?
            if let current = live[key.host] {
                guard key.generation >= current.generation else { return (nil, nil) }
                if key.generation > current.generation {
                    retired = current.session
                    live[key.host] = nil
                }
            }
            let entry = live[key.host] ?? makeSession(generation: key.generation)
            live[key.host] = entry
            let task = entry.session.dataTask(with: request)
            entry.router.register(events, for: task)
            return (task, retired)
        }
        retired?.finishTasksAndInvalidate()
        return task
    }

    private func makeSession(generation: UInt64) -> Live {
        let router = SessionEventRouter(metricsObserver: metricsObserver)
        let session = URLSession(
            configuration: SpeechSessionConfiguration.make(), delegate: router, delegateQueue: callbackQueue)
        return Live(generation: generation, session: session, router: router)
    }

    /// A session keeps its delegate until it is invalidated. Running transfers finish.
    deinit {
        for entry in live.withLock({ Array($0.values) }) { entry.session.finishTasksAndInvalidate() }
    }
}
