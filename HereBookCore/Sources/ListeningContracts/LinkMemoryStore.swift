import Foundation
import TTSControl

/// What `CloudGate.linkMemory` returned, with the wall-clock time it was taken at.
/// `LinkMemory` counts in seconds from that moment, so the date is what lets a relaunch
/// age it.
public struct SavedLinkMemory: Sendable, Equatable, Codable {
    public var savedAt: Date
    public var links: [LinkMemory]

    public init(savedAt: Date, links: [LinkMemory]) {
        self.savedAt = savedAt
        self.links = links
    }

    /// The memory as it stands at `now`, ready for `CloudGate.restoreLinkMemory`: gaps and
    /// ceilings have run down by the time that passed, ladder positions have not. A
    /// `savedAt` in the future (the wall clock was set back) counts as no time passed:
    /// `LinkMemory.aged(by:)` ignores a negative time.
    public func aged(to now: Date) -> [LinkMemory] {
        let elapsed = now.timeIntervalSince(savedAt)
        return links.map { $0.aged(by: elapsed) }
    }
}

/// Keeps PLAN 6.7 rule 4's loss gap level and size ceiling of every host across a restart
/// (PLAN 6.6: "the record survives restarts, and so do each host's loss gap level and
/// size ceiling").
///
/// Implemented by `Storage`. Called by `Listening`: `save` whenever a text request ended
/// in a loss or a clean success, `load` once at launch.
///
/// Invariants: one value for the whole device, replaced as a whole in one transaction;
/// `load` returns nil when nothing was ever saved, and may return nil after a save of a
/// memory with no links (`Storage` keeps one row per host, so there is nothing to read
/// back); a caller treats both as "nothing remembered". Calls are synchronous.
public protocol LinkMemoryStore: Sendable {
    func loadLinkMemory() throws -> SavedLinkMemory?
    func saveLinkMemory(_ memory: SavedLinkMemory) throws
}
