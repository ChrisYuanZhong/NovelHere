import Foundation
import Testing
import CoreModel

/// Decision 121: the map between a chapter's stored text and its shown text.
@Suite struct OffsetMapTests {
    /// Stored "0123456789" with [2,5) replaced by two units and [7,8) deleted:
    /// shown "01XY5689", edits [2,5)->[2,4) and [7,8)->[6,6).
    private let map = OffsetMap(replacing: [(2..<5, 2), (7..<8, 0)], storedLength: 10)

    @Test func identityMapsEveryOffsetToItself() {
        let identity = OffsetMap.identity(length: 7)
        #expect(identity.isIdentity)
        #expect(identity.storedLength == 7 && identity.shownLength == 7)
        for offset in 0...7 {
            #expect(identity.shown(fromStored: offset) == offset)
            #expect(identity.shownEnd(fromStored: offset) == offset)
            #expect(identity.stored(fromShown: offset) == offset)
            #expect(identity.storedEnd(fromShown: offset) == offset)
        }
        #expect(identity.shown(fromStored: 2..<5) == 2..<5)
        #expect(identity.stored(fromShown: 3..<3) == 3..<3)
        // Offsets outside the text are clamped.
        #expect(identity.shown(fromStored: -3) == 0)
        #expect(identity.stored(fromShown: 99) == 7)
        #expect(OffsetMap.identity(length: 0).shown(fromStored: 0..<0) == 0..<0)
    }

    @Test func theEditsRecordBothSidesAndTheLengthsAddUp() {
        #expect(!map.isIdentity)
        #expect(map.edits == [
            OffsetMap.Edit(stored: 2..<5, shown: 2..<4),
            OffsetMap.Edit(stored: 7..<8, shown: 6..<6),
        ])
        #expect(map.storedLength == 10)
        #expect(map.shownLength == 8)
    }

    @Test func textOutsideEveryEditOnlyMoves() {
        #expect([0, 1, 5, 6, 8, 9, 10].map { map.shown(fromStored: $0) } == [0, 1, 4, 5, 6, 7, 8])
        #expect([0, 1, 4, 5, 7, 8].map { map.stored(fromShown: $0) } == [0, 1, 5, 6, 9, 10])
    }

    @Test func anOffsetInsideAReplacedSpanMapsToItsStart() {
        #expect([2, 3, 4].map { map.shown(fromStored: $0) } == [2, 2, 2])
        #expect([2, 3].map { map.stored(fromShown: $0) } == [2, 2])
    }

    @Test func aRangeEndSnapsToTheSpansEnd() {
        // An end inside the span, or at its end, is the end of the other side.
        #expect([3, 4, 5].map { map.shownEnd(fromStored: $0) } == [4, 4, 4])
        #expect([3, 4].map { map.storedEnd(fromShown: $0) } == [5, 5])
        // An end at the span's start stays before it.
        #expect(map.shownEnd(fromStored: 2) == 2)
        #expect(map.storedEnd(fromShown: 2) == 2)
        // A shown range inside the replacement is the whole stored span, and the reverse.
        #expect(map.stored(fromShown: 3..<4) == 2..<5)
        #expect(map.shown(fromStored: 3..<4) == 2..<4)
        // Neighbors inside one span share it.
        #expect(map.stored(fromShown: 2..<3) == map.stored(fromShown: 3..<4))
    }

    @Test func aPositionInDeletedTextMovesToTheNextKeptCharacter() {
        // Stored 7 was deleted: it shows where stored 8 does.
        #expect(map.shown(fromStored: 7) == 6)
        #expect(map.shown(fromStored: 8) == 6)
        // The shown place of the deletion is the first kept character after it ...
        #expect(map.stored(fromShown: 6) == 8)
        // ... and a range ending there ends before the deleted text.
        #expect(map.storedEnd(fromShown: 6) == 7)
        #expect(map.stored(fromShown: 5..<6) == 6..<7)
        #expect(map.stored(fromShown: 6..<7) == 8..<9)
    }

    /// attack-correctness 2: at a deletion the point rule lies after the end rule.
    @Test func anEmptyRangeAtADeletionIsNotInverted() {
        #expect(map.stored(fromShown: 6..<6) == 8..<8)
        #expect(map.shown(fromStored: 7..<7) == 6..<6)
        // A stored range wholly inside deleted text shows as nothing.
        let deletion = OffsetMap(replacing: [(3..<9, 0)], storedLength: 12)
        #expect(deletion.shown(fromStored: 4..<6) == 3..<3)
        #expect(deletion.shown(fromStored: 3..<9) == 3..<3)
    }

    @Test func deletionsAtTheEndsOfTheText() {
        let trimmed = OffsetMap(replacing: [(0..<3, 0), (8..<10, 0)], storedLength: 10)
        #expect(trimmed.shownLength == 5)
        #expect(trimmed.shown(fromStored: 0) == 0)
        #expect(trimmed.shown(fromStored: 10) == 5)
        #expect(trimmed.shownEnd(fromStored: 10) == 5)
        // The first shown character is the first kept one; the text ends before what was
        // deleted at its end.
        #expect(trimmed.stored(fromShown: 0) == 3)
        #expect(trimmed.stored(fromShown: 0..<5) == 3..<8)
        #expect(trimmed.stored(fromShown: 5) == 10)
        // Everything deleted.
        let emptied = OffsetMap(replacing: [(0..<4, 0)], storedLength: 4)
        #expect(emptied.shownLength == 0)
        #expect((0...4).map { emptied.shown(fromStored: $0) } == [0, 0, 0, 0, 0])
        #expect(emptied.stored(fromShown: 0) == 4)
        #expect(emptied.storedEnd(fromShown: 0) == 0)
    }

    /// attack-correctness 6: edits that abut are kept apart, so a place in the second is not
    /// thrown back to the start of the first.
    @Test func abuttingEditsStayApart() {
        // Stored [2,4) -> one unit, [4,6) deleted, [6,7) -> three units.
        let abutting = OffsetMap(replacing: [(2..<4, 1), (4..<6, 0), (6..<7, 3)], storedLength: 9)
        #expect(abutting.edits.map(\.shown) == [2..<3, 3..<3, 3..<6])
        #expect([2, 3, 4, 5, 6, 7].map { abutting.shown(fromStored: $0) } == [2, 2, 3, 3, 3, 6])
        #expect([2, 3, 4, 5, 6].map { abutting.stored(fromShown: $0) } == [2, 6, 6, 6, 7])
        #expect(abutting.storedEnd(fromShown: 3) == 4)
        #expect(abutting.stored(fromShown: 3..<6) == 6..<7)
        #expect(abutting.shown(fromStored: 6..<7) == 3..<6)
    }

    @Test(arguments: 0..<300)
    func mappingIsMonotoneAndRoundTripsAreIdempotent(seed: Int) {
        var rng = SplitMix64(seed: UInt64(seed) &* 7919 &+ 3)
        let storedLength = Int.random(in: 0...60, using: &rng)
        var replacements: [(stored: Range<Int>, shownLength: Int)] = []
        var cursor = 0
        while cursor < storedLength, Int.random(in: 0..<6, using: &rng) > 0 {
            let lower = cursor + (Bool.random(using: &rng) ? 0 : Int.random(in: 0...8, using: &rng))
            guard lower < storedLength else { break }
            let upper = min(lower + Int.random(in: 1...6, using: &rng), storedLength)
            replacements.append((lower..<upper, Bool.random(using: &rng) ? 0 : Int.random(in: 1...7, using: &rng)))
            cursor = upper
        }
        let map = OffsetMap(replacing: replacements, storedLength: storedLength)

        // The edits' invariants, and the lengths.
        var storedEnd = 0
        var shownEnd = 0
        for edit in map.edits {
            #expect(!edit.stored.isEmpty)
            #expect(edit.stored.lowerBound >= storedEnd)
            // The text between two edits is as long on both sides.
            #expect(edit.shown.lowerBound - shownEnd == edit.stored.lowerBound - storedEnd)
            storedEnd = edit.stored.upperBound
            shownEnd = edit.shown.upperBound
        }
        #expect(map.shownLength - shownEnd == map.storedLength - storedEnd)
        #expect(map.isIdentity == replacements.isEmpty)

        let stored = Array(0...map.storedLength)
        let shown = Array(0...map.shownLength)
        func isMonotone(_ values: [Int]) -> Bool { zip(values, values.dropFirst()).allSatisfy { $0 <= $1 } }
        #expect(isMonotone(stored.map { map.shown(fromStored: $0) }))
        #expect(isMonotone(stored.map { map.shownEnd(fromStored: $0) }))
        #expect(isMonotone(shown.map { map.stored(fromShown: $0) }))
        #expect(isMonotone(shown.map { map.storedEnd(fromShown: $0) }))

        // The ends of the text. A deletion at the very start or end is the exception the
        // rules make on purpose: the first shown place is the first kept character, and the
        // shown text ends before what was deleted at its end.
        #expect(map.shown(fromStored: 0) == 0)
        #expect(map.shownEnd(fromStored: 0) == 0)
        #expect(map.storedEnd(fromShown: 0) == 0)
        #expect(map.shown(fromStored: map.storedLength) == map.shownLength)
        #expect(map.shownEnd(fromStored: map.storedLength) == map.shownLength)
        #expect(map.stored(fromShown: map.shownLength) == map.storedLength)

        for offset in stored {
            let there = map.shown(fromStored: offset)
            #expect((0...map.shownLength).contains(there))
            #expect(map.shown(fromStored: map.stored(fromShown: there)) == there)
            #expect(map.shownEnd(fromStored: offset) >= there)
            let insideEdit = map.edits.contains { $0.stored.lowerBound < offset && offset < $0.stored.upperBound }
            if !insideEdit, !map.edits.contains(where: { $0.stored.lowerBound == offset }) {
                // Outside every edit, a place and an end are the same place, and it comes back.
                #expect(map.shownEnd(fromStored: offset) == there)
                #expect(map.stored(fromShown: there) == offset)
            }
        }
        for offset in shown {
            let there = map.stored(fromShown: offset)
            #expect((0...map.storedLength).contains(there))
            #expect(map.stored(fromShown: map.shown(fromStored: there)) == there)
            #expect(map.shown(fromStored: there) <= offset)
        }

        // Ranges are never inverted, empty ones included; a shown range with text has stored
        // text, with both bounds in order with its neighbors'.
        for lower in shown {
            for upper in lower...map.shownLength {
                let range = map.stored(fromShown: lower..<upper)
                #expect(range.lowerBound <= range.upperBound)
                if lower < upper { #expect(!range.isEmpty) }
                #expect(range.upperBound <= map.storedLength)
            }
        }
        for lower in stored {
            for upper in lower...map.storedLength {
                let range = map.shown(fromStored: lower..<upper)
                #expect(range.lowerBound <= range.upperBound && range.upperBound <= map.shownLength)
            }
        }
    }
}
