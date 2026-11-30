import Foundation

/// PLAN 8: an intent's `perform()` returns once the command is committed, "with a 5 s
/// internal deadline" after which it reports what happened instead of hanging.
///
/// The work (waiting for the launch, then the facade's call) runs in a task of its own and
/// `run` returns whichever comes first, its result or the deadline. The work is not cut
/// short when the deadline wins: the coordinator's commands always run to the end (they
/// are shielded from cancellation), so a slow play still starts, and the intent says so
/// (`IntentFailure.overdue`) rather than leaving Siri waiting.
enum IntentDeadline {
    static let duration = Duration.seconds(5)

    enum Outcome<Value: Sendable>: Sendable {
        case done(Value)
        case failed(IntentFailure)
        case overdue

        /// The value, or the failure (`.overdue` included) thrown for the system to show.
        func value() throws(IntentFailure) -> Value {
            switch self {
            case .done(let value): value
            case .failed(let failure): throw failure
            case .overdue: throw .overdue
            }
        }
    }

    /// - Parameters:
    ///   - expiry: returns when the deadline has passed; tests pass one they control.
    ///   - work: the command, on the main actor like the facade.
    static func run<Value: Sendable>(
        expiry: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: duration) },
        _ work: @escaping @MainActor () async throws(IntentFailure) -> Value
    ) async -> Outcome<Value> {
        await withCheckedContinuation { continuation in
            let first = FirstOutcome(continuation)
            let timer = Task {
                await expiry()
                // A sleep ends early when the work finished first and cancelled it.
                guard !Task.isCancelled else { return }
                first.resume(with: .overdue)
            }
            Task {
                let outcome: Outcome<Value>
                do throws(IntentFailure) {
                    outcome = .done(try await work())
                } catch {
                    outcome = .failed(error)
                }
                first.resume(with: outcome)
                timer.cancel()
            }
        }
    }

    /// Resumes the continuation once, with whichever outcome arrives first.
    private final class FirstOutcome<Value: Sendable> {
        private var continuation: CheckedContinuation<Outcome<Value>, Never>?

        init(_ continuation: CheckedContinuation<Outcome<Value>, Never>) {
            self.continuation = continuation
        }

        func resume(with outcome: Outcome<Value>) {
            continuation?.resume(returning: outcome)
            continuation = nil
        }
    }
}
