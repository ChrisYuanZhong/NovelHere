import CoreModel
import Foundation

/// How a KF8 book's text is cut up, read from its indexes before any text is decompressed.
///
/// The text's first flow holds the book's (X)HTML files taken apart: each file's skeleton
/// (the markup around its content, from the skeleton index) followed by its fragments (the
/// content, from the fragment index), file after file. A file is put back together by
/// inserting each of its fragments, in order, at the fragment's insert position: a byte
/// offset in the reassembled flow, so the part's own offset is that minus where the
/// skeleton starts. Positions anywhere in the book (`kindle:pos:fid` links, the table of
/// contents) are offsets into a fragment, and so offsets into the reassembled flow.
///
/// Sources: the MIT-licensed documentation of kindling (`src/kf8.rs`: the flow layout, the
/// skeleton and fragment tags, fragment names as insert positions, `kindle:pos:fid` in base
/// 32). The insertion of several fragments into one skeleton follows what books are found
/// to hold, checked against the owner's test books.
struct KF8Layout: Sendable {
    /// One reassembled file: a chapter.
    struct Part: Sendable, Equatable {
        /// Where the skeleton is in the first flow.
        var skeleton: Range<Int>
        var fragments: [Fragment]
        /// Where the reassembled part is in the reassembled flow.
        var span: Range<Int>
    }

    struct Fragment: Sendable, Equatable {
        /// Where the fragment goes in its part as reassembled so far.
        var insertOffset: Int
        /// Where its bytes are in the first flow.
        var source: Range<Int>
    }

    /// The most fragments one part may have; reassembly costs grow with their square when a
    /// book inserts them out of order.
    static let maxFragmentsPerPart = 20_000

    private(set) var parts: [Part]
    /// Each fragment's insert position, by fragment number (as `kindle:pos:fid` counts them).
    private let fragmentPositions: [Int]

    /// - Parameter flowLength: the length of the first flow, which bounds every range.
    init(skeletons: MOBIIndex?, fragments: MOBIIndex?, flowLength: Int) throws(BookImportError) {
        var fragmentEntries: [(position: Int, length: Int)] = []
        if let fragments {
            for entry in fragments.entries {
                // The name is the insert position, in decimal.
                let name = fragments.name(of: entry)
                guard let position = Int(name.prefix(16)), let length = entry.value(6, at: 1) else {
                    throw BookImportError.malformed("bad fragment entry")
                }
                fragmentEntries.append((position, length))
            }
        }
        fragmentPositions = fragmentEntries.map(\.position)

        guard let skeletons, !skeletons.entries.isEmpty else {
            // No skeletons: the flow is taken for one document.
            parts = [Part(skeleton: 0..<flowLength, fragments: [], span: 0..<flowLength)]
            return
        }
        var parts: [Part] = []
        var nextFragment = 0
        for entry in skeletons.entries {
            guard let count = entry.value(1), let start = entry.value(6, at: 0), let length = entry.value(6, at: 1) else {
                throw BookImportError.malformed("bad skeleton entry")
            }
            guard count <= Self.maxFragmentsPerPart else { throw BookImportError.malformed("part of \(count) fragments") }
            let skeleton = Self.clamp(start, length, to: flowLength)
            var source = skeleton.upperBound
            var assembledLength = skeleton.count
            var partFragments: [Fragment] = []
            // A skeleton may claim more fragments than are left: it gets those there are, in
            // time proportional to them, not to its claim.
            for _ in 0..<min(count, fragmentEntries.count - nextFragment) {
                let fragment = fragmentEntries[nextFragment]
                nextFragment += 1
                let range = Self.clamp(source, fragment.length, to: flowLength)
                source = range.upperBound
                partFragments.append(Fragment(insertOffset: fragment.position - start, source: range))
                assembledLength += range.count
            }
            parts.append(Part(skeleton: skeleton, fragments: partFragments, span: start..<(start + assembledLength)))
        }
        self.parts = parts
    }

    /// The position a `kindle:pos:fid` link or a table of contents entry names.
    func position(fragment: Int, offset: Int) -> Int? {
        guard fragmentPositions.indices.contains(fragment), offset >= 0 else { return nil }
        return fragmentPositions[fragment] + offset
    }

    /// The part a position is in, and the offset into the reassembled part.
    func locate(_ position: Int) -> (part: Int, offset: Int)? {
        guard position >= 0, let first = parts.first, position >= first.span.lowerBound else { return nil }
        // The last part that starts at or before the position.
        var low = 0
        var high = parts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if parts[middle].span.lowerBound <= position { low = middle } else { high = middle - 1 }
        }
        let part = parts[low]
        guard position <= part.span.upperBound else { return nil }
        return (low, position - part.span.lowerBound)
    }

    /// The length of part `index` as `assemble` makes it from a first flow of `flowSize` bytes.
    func size(of index: Int, flowSize: Int) -> Int {
        let part = parts[index]
        func count(_ range: Range<Int>) -> Int { min(range.upperBound, flowSize) - min(range.lowerBound, flowSize) }
        return part.fragments.reduce(count(part.skeleton)) { $0 + count($1.source) }
    }

    /// Part `index` put back together from `flow` (the first flow's bytes).
    ///
    /// The part is kept as a list of ranges of the flow while fragments go in, so inserting
    /// costs no copying; a fragment's insert offset is clamped into the part as it stands.
    func assemble(_ index: Int, from flow: ArraySlice<UInt8>) -> [UInt8] {
        let part = parts[index]
        let base = flow.startIndex
        let limit = flow.count
        func bounded(_ range: Range<Int>) -> Range<Int> {
            (base + min(range.lowerBound, limit))..<(base + min(range.upperBound, limit))
        }
        var segments: [Range<Int>] = [bounded(part.skeleton)]
        var length = segments[0].count
        for fragment in part.fragments {
            let source = bounded(fragment.source)
            let offset = min(max(fragment.insertOffset, 0), length)
            // The segment the offset falls in, searched from the end: real books insert each
            // fragment just after the one before, in front of the skeleton's closing tags.
            var segmentIndex = segments.count
            var segmentStart = length
            while segmentIndex > 0, segmentStart > offset {
                segmentIndex -= 1
                segmentStart -= segments[segmentIndex].count
            }
            if segmentStart == offset {
                segments.insert(source, at: segmentIndex)
            } else {
                // Inside a segment: split it around the fragment.
                let segment = segments[segmentIndex]
                let cut = segment.lowerBound + (offset - segmentStart)
                segments[segmentIndex] = segment.lowerBound..<cut
                segments.insert(contentsOf: [source, cut..<segment.upperBound], at: segmentIndex + 1)
            }
            length += source.count
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(length)
        for segment in segments {
            bytes.append(contentsOf: flow[segment])
        }
        return bytes
    }

    private static func clamp(_ start: Int, _ length: Int, to limit: Int) -> Range<Int> {
        let lower = min(max(start, 0), limit)
        return lower..<min(lower + max(length, 0), limit)
    }
}
