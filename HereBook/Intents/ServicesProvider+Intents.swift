import Foundation
import Listening
import ListeningCoordinator
import OSLog

// What every intent does first: wait for the launch (not for a window, the library's list
// or any book to be parsed, PLAN 8 cold start), then call the facade within the deadline.
extension ServicesProvider {
    private static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "Intents")

    /// The launched facade; a failed launch is `IntentFailure.launch`.
    func services() async throws(IntentFailure) -> HereBookServices {
        do throws(LaunchError) {
            return try await ready()
        } catch {
            throw .launch(error)
        }
    }

    /// `work` with the launched facade, within PLAN 8's 5 s deadline (`IntentDeadline`). The
    /// time it took is logged under the intent's name (no book text, no key), which is how a
    /// cold start's time to commit is read in the simulator.
    func perform<Value: Sendable>(
        _ name: String, _ work: @escaping @MainActor (HereBookServices) async throws(IntentFailure) -> Value
    ) async throws(IntentFailure) -> Value {
        let clock = ContinuousClock()
        let started = clock.now
        let outcome = await IntentDeadline.run { () async throws(IntentFailure) -> Value in
            try await work(try await self.services())
        }
        let milliseconds = (clock.now - started) / .milliseconds(1)
        Self.logger.info("\(name, privacy: .public): \(outcome.logText, privacy: .public) after \(milliseconds, format: .fixed(precision: 0)) ms")
        return try outcome.value()
    }
}

extension IntentDeadline.Outcome {
    /// What the log says of the outcome: what a play committed to (`PlayStart`), never a
    /// value that could hold book text.
    fileprivate var logText: String {
        switch self {
        case .done(let start as PlayStart): "committed (\(start))"
        case .done: "done"
        case .failed(let failure): "failed (\(failure))"
        case .overdue: "overdue"
        }
    }
}
