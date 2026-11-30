import Foundation
import TTSControl

/// What `CloudGate.linkMemory` and `CloudGate.configHealthMemory` returned, with the
/// wall-clock time they were taken at. Both count in seconds from that moment, so the date
/// is what lets a relaunch age them.
public struct SavedLinkMemory: Sendable, Equatable, Codable {
    public var savedAt: Date
    public var links: [LinkMemory]
    /// Each config's 429 run and quota state (design-3 §6.4). Absent from what earlier
    /// builds saved, which reads as none.
    public var configs: [ConfigHealthMemory]

    public init(savedAt: Date, links: [LinkMemory], configs: [ConfigHealthMemory] = []) {
        self.savedAt = savedAt
        self.links = links
        self.configs = configs
    }

    private enum CodingKeys: String, CodingKey {
        case savedAt, links, configs
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        savedAt = try container.decode(Date.self, forKey: .savedAt)
        links = try container.decode([LinkMemory].self, forKey: .links)
        configs = try container.decodeIfPresent([ConfigHealthMemory].self, forKey: .configs) ?? []
    }

    /// Nothing to restore: no host and no config remembered.
    public var isEmpty: Bool { links.isEmpty && configs.isEmpty }

    /// The memory as it stands at `now`, ready for `CloudGate.restoreLinkMemory`: gaps and
    /// ceilings have run down by the time that passed, ladder positions have not. A
    /// `savedAt` in the future (the wall clock was set back) counts as no time passed:
    /// `LinkMemory.aged(by:)` ignores a negative time.
    public func aged(to now: Date) -> [LinkMemory] {
        let elapsed = now.timeIntervalSince(savedAt)
        return links.map { $0.aged(by: elapsed) }
    }

    /// The configs' memory as it stands at `now`, ready for `CloudGate.restoreConfigHealth`:
    /// aged by the time that passed, without the memories whose newest evidence is more than
    /// 24 h old (`ConfigHealthMemory.aged(by:)`), and without those that began before the
    /// start of the config's current usage month, when a new month gives a used-up key its
    /// characters back.
    ///
    /// - Parameter usageMonthStart: the start of the current usage month of the config's
    ///   key (`UsagePeriod.start`); nil when unknown, which keeps the memory.
    public func agedConfigs(
        to now: Date, usageMonthStart: (_ configID: String) -> Date? = { _ in nil }
    ) -> [ConfigHealthMemory] {
        let elapsed = now.timeIntervalSince(savedAt)
        return configs.compactMap { memory in
            if let start = usageMonthStart(memory.configID), memory.began(before: start, takenAt: savedAt) {
                return nil
            }
            return memory.aged(by: elapsed)
        }
    }
}

/// Keeps PLAN 6.7 rule 4's loss gap level and size ceiling of every host across a restart
/// (PLAN 6.6: "the record survives restarts, and so do each host's loss gap level and
/// size ceiling").
///
/// Implemented by `Storage`. Called by `Listening`: `save` whenever a text request ended
/// in a loss or a clean success, `load` once at launch.
///
/// Invariants: one value for the whole device, replaced as a whole in one transaction
/// (the hosts and the configs together); `load` returns nil when nothing was ever saved,
/// and may return nil after a save of a memory with no links and no configs (`Storage`
/// keeps one row per host and one per config, so there is nothing to read back); a caller
/// treats both as "nothing remembered". Calls are synchronous.
public protocol LinkMemoryStore: Sendable {
    func loadLinkMemory() throws -> SavedLinkMemory?
    func saveLinkMemory(_ memory: SavedLinkMemory) throws
}
