import Foundation

/// Runs pieces of async work one after another, in the order they were handed over, and
/// lets each caller wait for its own.
///
/// The facade pushes configs and settings to the scheduler and the coordinator through
/// one of these: a push made after a write and one made by an observation of the same
/// table must arrive in the order they were made, or the older list could win.
@MainActor
final class InOrderQueue {
    private var last: Task<Void, Never>?

    func run(_ work: @escaping @Sendable () async -> Void) async {
        let previous = last
        let task = Task {
            await previous?.value
            await work()
        }
        last = task
        await task.value
    }
}
