/// Values kept within a budget of cost units, the least recently used going first.
///
/// `BookLibrary` keeps three: prepared chapters (cost: estimated bytes, budget:
/// `cacheBudgetBytes`), memory-mapped text files and opened EPUBs (cost 1 each, budget: how
/// many books). A value inside the actor; not shared.
///
/// Invariant: `totalCost <= budget` after every call. A value that costs more than the whole
/// budget is not kept.
struct RecentlyUsed<Key: Hashable, Value> {
    fileprivate struct Entry {
        var value: Value
        var cost: Int
        var lastUse: UInt64
    }

    let budget: Int
    private(set) var totalCost = 0
    private var entries: [Key: Entry] = [:]
    private var useCount: UInt64 = 0

    init(budget: Int) {
        self.budget = budget
    }

    var count: Int { entries.count }

    var keys: Set<Key> { Set(entries.keys) }

    /// The value, which becomes the most recently used.
    mutating func value(for key: Key) -> Value? {
        guard entries[key] != nil else { return nil }
        useCount += 1
        entries[key]?.lastUse = useCount
        return entries[key]?.value
    }

    /// Keeps the value as the most recently used, replacing one under the same key, and lets
    /// the least recently used go until the budget holds.
    mutating func insert(_ value: Value, for key: Key, cost: Int) {
        removeValue(for: key)
        guard cost <= budget else { return }
        while totalCost + cost > budget, let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse })?.key {
            removeValue(for: oldest)
        }
        useCount += 1
        entries[key] = Entry(value: value, cost: cost, lastUse: useCount)
        totalCost += cost
    }

    mutating func removeValue(for key: Key) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        totalCost -= entry.cost
    }

    mutating func removeAll(where shouldRemove: (Key) -> Bool) {
        for key in entries.keys.filter(shouldRemove) {
            removeValue(for: key)
        }
    }
}

/// A copy may leave the actor: the tests read the library's caches that way.
extension RecentlyUsed: Sendable where Key: Sendable, Value: Sendable {}

extension RecentlyUsed.Entry: Sendable where Key: Sendable, Value: Sendable {}
