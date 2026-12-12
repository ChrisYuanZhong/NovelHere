#if DEBUG
import Foundation
import Synchronization

/// The DEBUG spend guard of the live Azure runs in the simulator (design-2 §2.5, the build
/// plan's §10): a budget of keyed requests and billed characters, enforced at the one place
/// every keyed request is built (`RequestFactory`), so a run cannot spend more than it was
/// given, whatever the code under test does. Release builds do not compile it.
///
/// Its rules:
/// - **Off with nothing stored.** Ordinary DEBUG work is not limited.
/// - **Armed once.** `armIfUnarmed` stores a remainder only when none is stored. When one is
///   stored, the argument is ignored and what is left stands, so passing the launch argument
///   again on every relaunch of a run keeps one budget. Only `reset()` removes it.
/// - **Persistent.** The remainder lives in a `SpendGuardStore` (the app's persistent
///   UserDefaults, `UserDefaultsSpendGuardStore`), written before each admitted request is
///   built, so a new instance (a relaunch, a kill) continues from it.
/// - **Refuses before building.** Every keyed request asks `admitKeyedRequest` with the
///   characters `BillableCounter` counts for it (0 for the voice list); a request beyond the
///   remainder is never built and ends as `LocalRequestFailure.spendGuard`. An exhausted
///   guard refuses every keyed request.
/// - **Keyless checks are counted, never refused**: they carry no key and bill nothing.
///
/// The app installs one guard for the process (`install`), and only under `DEBUG` and
/// `targetEnvironment(simulator)`, so it cannot be armed on a device. Every provider that
/// was not given a guard of its own asks the installed one.
public final class AzureSpendGuard: RequestBudget {
    /// The UserDefaults key of the launch argument that arms the guard
    /// (`-NHAzureBudget requests:characters`, `armIfUnarmed`).
    public static let budgetArgumentKey = "NHAzureBudget"
    /// The UserDefaults key of the launch argument that removes the remainder
    /// (`-NHAzureBudgetReset 1`, `reset()`).
    public static let resetArgumentKey = "NHAzureBudgetReset"

    /// Keyed requests and billed characters, as Azure bills them (`BillableCounter`).
    public struct Budget: Sendable, Equatable, Codable, CustomStringConvertible {
        public var requests: Int
        public var characters: Int

        public init(requests: Int, characters: Int) {
            self.requests = max(0, requests)
            self.characters = max(0, characters)
        }

        /// The launch argument's form, "24:5500" (requests, then characters); nil for
        /// anything else, negative numbers included.
        public init?(argument: String) {
            let parts = argument.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let requests = Int(parts[0]), let characters = Int(parts[1]),
                  requests >= 0, characters >= 0 else { return nil }
            self.init(requests: requests, characters: characters)
        }

        /// "24:5500", the argument's form.
        public var description: String { "\(requests):\(characters)" }

        /// Room for one more request of `characters`.
        public func allows(characters billed: Int) -> Bool {
            requests >= 1 && characters >= max(0, billed)
        }
    }

    /// What the guard did, for the app's log (numbers only: never a key, never text).
    public enum Event: Sendable, Equatable {
        /// `armIfUnarmed` stored this budget.
        case armed(Budget)
        /// `armIfUnarmed` was called while a remainder was stored: the argument was ignored.
        case argumentIgnored(remaining: Budget)
        /// `reset()` removed the remainder: the guard is off.
        case reset
        /// A keyed request was admitted; `remaining` is what is left after it.
        case admitted(characters: Int, remaining: Budget)
        /// A keyed request was refused and not built.
        case refused(characters: Int, remaining: Budget)
        /// A request that was admitted was not built after all (its key could not be
        /// used): it was given back.
        case returned(characters: Int, remaining: Budget)
        /// A keyless check was built; `count` is the number since this guard was made.
        case keylessCheck(count: Int)
    }

    private struct State {
        var remainder: Budget?
        var keylessChecks = 0
        var refusals = 0
    }

    private let store: any SpendGuardStore
    private let observer: (@Sendable (Event) -> Void)?
    private let state: Mutex<State>

    /// - Parameters:
    ///   - store: where the remainder is kept between launches; read once, here.
    ///   - observer: told every event, after the change, outside the guard's lock.
    public init(store: any SpendGuardStore, observer: (@Sendable (Event) -> Void)? = nil) {
        self.store = store
        self.observer = observer
        state = Mutex(State(remainder: store.loadRemainder()))
    }

    // MARK: Arming

    /// What is left; nil while the guard is off.
    public var remainder: Budget? { state.withLock { $0.remainder } }

    var isArmed: Bool { remainder != nil }

    /// Keyless checks built since this guard was made.
    public var keylessChecks: Int { state.withLock { $0.keylessChecks } }

    /// Keyed requests refused since this guard was made.
    public var refusals: Int { state.withLock { $0.refusals } }

    /// Stores `budget` as the remainder when none is stored (the launch argument
    /// `-NHAzureBudget 24:5500`). When one is stored, nothing changes. Returns the remainder
    /// in force afterward.
    @discardableResult
    public func armIfUnarmed(_ budget: Budget) -> Budget {
        let (remainder, event): (Budget, Event) = state.withLock { state in
            if let stored = state.remainder { return (stored, .argumentIgnored(remaining: stored)) }
            store.saveRemainder(budget)
            state.remainder = budget
            return (budget, .armed(budget))
        }
        observer?(event)
        return remainder
    }

    @discardableResult
    public func armIfUnarmed(requests: Int, characters: Int) -> Budget {
        armIfUnarmed(Budget(requests: requests, characters: characters))
    }

    /// Removes the remainder (`-NHAzureBudgetReset 1`): the guard is off until it is armed
    /// again.
    public func reset() {
        state.withLock { state in
            store.removeRemainder()
            state.remainder = nil
        }
        observer?(.reset)
    }

    // MARK: RequestBudget

    func admitKeyedRequest(billedCharacters: Int) -> Bool {
        let billed = max(0, billedCharacters)
        let (admitted, event): (Bool, Event?) = state.withLock { state in
            guard let remainder = state.remainder else { return (true, nil) }
            guard remainder.allows(characters: billed) else {
                state.refusals += 1
                return (false, .refused(characters: billed, remaining: remainder))
            }
            let left = Budget(requests: remainder.requests - 1, characters: remainder.characters - billed)
            // Written before the request is built: a kill right after it cannot give the
            // request back.
            store.saveRemainder(left)
            state.remainder = left
            return (true, .admitted(characters: billed, remaining: left))
        }
        if let event { observer?(event) }
        return admitted
    }

    func returnKeyedRequest(billedCharacters: Int) {
        let billed = max(0, billedCharacters)
        let event: Event? = state.withLock { state in
            guard let remainder = state.remainder else { return nil }
            let back = Budget(requests: remainder.requests + 1, characters: remainder.characters + billed)
            store.saveRemainder(back)
            state.remainder = back
            return .returned(characters: billed, remaining: back)
        }
        if let event { observer?(event) }
    }

    func noteKeylessCheck() {
        let count = state.withLock { state in
            state.keylessChecks += 1
            return state.keylessChecks
        }
        observer?(.keylessCheck(count: count))
    }

    // MARK: The process's guard

    private static let current = Mutex<AzureSpendGuard?>(nil)

    /// The guard every provider without one of its own asks; nil (no guard) until the app
    /// installs one.
    public static var installed: AzureSpendGuard? { current.withLock { $0 } }

    /// Installs `spendGuard` for the process, or with nil removes it. Call it before the
    /// first request: the app does, at launch, in the simulator only.
    public static func install(_ spendGuard: AzureSpendGuard?) {
        current.withLock { $0 = spendGuard }
    }
}

/// Where `AzureSpendGuard` keeps its remainder. Calls are synchronous and quick.
public protocol SpendGuardStore: Sendable {
    func loadRemainder() -> AzureSpendGuard.Budget?
    func saveRemainder(_ remainder: AzureSpendGuard.Budget)
    func removeRemainder()
}

/// The remainder in UserDefaults, under `NHAzureBudgetRemainder`: a key apart from the
/// launch argument's own (`NHAzureBudget`), because launch arguments live in a volatile
/// domain that a relaunch without them does not have. It holds two numbers, nothing else.
public struct UserDefaultsSpendGuardStore: SpendGuardStore, @unchecked Sendable {
    public static let remainderKey = "NHAzureBudgetRemainder"

    private let defaults: UserDefaults
    private let key: String

    /// `UserDefaults` is thread-safe; it is not marked `Sendable` in every SDK.
    public init(defaults: UserDefaults = .standard, key: String = UserDefaultsSpendGuardStore.remainderKey) {
        self.defaults = defaults
        self.key = key
    }

    public func loadRemainder() -> AzureSpendGuard.Budget? {
        guard let stored = defaults.dictionary(forKey: key),
              let requests = (stored["requests"] as? NSNumber)?.intValue,
              let characters = (stored["characters"] as? NSNumber)?.intValue else { return nil }
        return AzureSpendGuard.Budget(requests: requests, characters: characters)
    }

    public func saveRemainder(_ remainder: AzureSpendGuard.Budget) {
        defaults.set(["requests": remainder.requests, "characters": remainder.characters], forKey: key)
    }

    public func removeRemainder() {
        defaults.removeObject(forKey: key)
    }
}
#endif
