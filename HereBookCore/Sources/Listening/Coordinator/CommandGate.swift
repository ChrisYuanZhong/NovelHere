/// Lets the coordinator's work in one piece at a time. Commands, renderer and scheduler
/// events, due timers and finished on-device renders all enter through it and keep it
/// across their `await`s, so none of them resumes into state another one changed halfway
/// (main-actor reentrancy). Work inside the gate never enters it again.
@MainActor
final class CommandGate {
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Nothing runs and nothing waits.
    var isIdle: Bool { !isBusy && waiters.isEmpty }

    /// Runs `work` once everything that entered before it has left, in arrival order.
    func run<Value, Failure: Error>(_ work: () async throws(Failure) -> Value) async throws(Failure) -> Value {
        await enter()
        defer { leave() }
        return try await work()
    }

    private func enter() async {
        guard isBusy else {
            isBusy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func leave() {
        if waiters.isEmpty {
            isBusy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}
