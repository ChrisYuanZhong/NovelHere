/// The keys used last, at most `capacity` of them: how `ChapterPlans` and
/// `DownloadChapters` decide which chapters' sentences and coverage they keep. Pure.
struct RecentlyUsed<Key: Hashable & Sendable>: Sendable {
    let capacity: Int
    private var lastUse: [Key: UInt64] = [:]
    private var uses: UInt64 = 0

    init(capacity: Int) {
        self.capacity = capacity
    }

    /// Marks `key` used. Returns the key used longest ago when that makes more than
    /// `capacity`; it is no longer kept, and the caller drops what it keeps under it.
    mutating func use(_ key: Key) -> Key? {
        uses += 1
        lastUse[key] = uses
        guard lastUse.count > capacity, let oldest = lastUse.min(by: { $0.value < $1.value })?.key else { return nil }
        lastUse[oldest] = nil
        return oldest
    }

    /// Forgets the keys `shouldForget` names.
    mutating func forget(where shouldForget: (Key) -> Bool) {
        lastUse = lastUse.filter { !shouldForget($0.key) }
    }
}
