import Foundation

/// What is on the player node, as runs of one item's samples laid on the renderer's
/// timeline (`RenderClock`). It answers which item and sample a timeline position is, and
/// what has to be scheduled again when the player node is stopped in the middle.
///
/// Segments are kept until they are rendered. Used by `EngineAudioRenderer` only.
struct RenderTimeline {
    struct Segment: Equatable {
        /// The queued item, by the serial number the renderer gave it.
        var item: UInt64
        /// Timeline sample of the segment's first sample.
        var start: Int64
        /// The item's own sample (the timeline of `PCMChunk.startSample`) at `start`.
        var itemStart: Int
        var count: Int

        var end: Int64 { start + Int64(count) }
    }

    private(set) var segments: [Segment] = []

    /// One past the last scheduled sample; 0 when nothing was ever scheduled.
    private(set) var scheduledEnd: Int64 = 0

    /// Adds samples of `item` at `start`, which is at or after `scheduledEnd`.
    mutating func append(item: UInt64, itemStart: Int, count: Int, at start: Int64) {
        guard count > 0 else { return }
        segments.append(Segment(item: item, start: start, itemStart: itemStart, count: count))
        scheduledEnd = start + Int64(count)
    }

    /// Forgets what lies at and after `position` (the player node was stopped there).
    /// Returns, per item that lost samples, the item sample its scheduling continues at.
    mutating func cut(at position: Int64) -> [UInt64: Int] {
        var resume: [UInt64: Int] = [:]
        var kept: [Segment] = []
        for var segment in segments {
            guard segment.end > position else {
                kept.append(segment)
                continue
            }
            let keptCount = Int(max(position - segment.start, 0))
            resume[segment.item] = min(resume[segment.item] ?? .max, segment.itemStart + keptCount)
            if keptCount > 0 {
                segment.count = keptCount
                kept.append(segment)
            }
        }
        segments = kept
        scheduledEnd = min(scheduledEnd, max(position, kept.last?.end ?? 0))
        return resume
    }

    /// Drops the segments that lie wholly before `position`.
    mutating func removeRendered(before position: Int64) {
        segments.removeAll { $0.end <= position }
    }

    /// Whether samples of `item` at or after its own sample `itemSample` lie after
    /// `position`: scheduled, and not yet delivered by a player node that has got to
    /// `position`.
    func holds(item: UInt64, fromItemSample itemSample: Int, after position: Int64) -> Bool {
        segments.contains { $0.item == item && $0.end > position && $0.itemStart + $0.count > itemSample }
    }

    /// The item sample of `item` that lies at `position`, or the nearest one scheduled
    /// before it; nil when no segment of the item starts at or before `position`.
    func itemSample(of item: UInt64, at position: Int64) -> Int? {
        segments.last { $0.item == item && $0.start <= position }.map {
            $0.itemStart + Int(min(position - $0.start, Int64($0.count)))
        }
    }

    /// The item and item sample at `position`, or the first one after it when `position`
    /// lies in a gap; nil when nothing is scheduled at or after `position`.
    func entry(at position: Int64) -> (item: UInt64, sample: Int)? {
        segments.first { $0.end > position }.map {
            ($0.item, $0.itemStart + Int(max(position - $0.start, 0)))
        }
    }
}
