import CoreGraphics
import Testing
@testable import NovelHere

/// The scrolling reader's strip of chapters: whole-point origins, and every change above the
/// screen paid back by a shift that keeps the text on screen still.
struct ScrollStripTests {
    typealias Extent = ScrollStrip.Extent

    /// A whole chapter: a lead above and a tail below its column.
    private func complete(top: CGFloat = 0, bottom: CGFloat) -> Extent {
        Extent(columnTop: top, columnBottom: bottom, lead: 74, tail: 62)
    }

    /// Where a column y of a chapter is on screen at `offset`.
    private func screenY(_ strip: ScrollStrip, chapter: Int, columnY: CGFloat, offset: CGFloat) -> CGFloat? {
        strip.block(chapter: chapter).map { $0.stripY(columnY) - offset }
    }

    @Test func aResetPutsTheTopAtZero() throws {
        var strip = ScrollStrip()
        strip.reset(chapter: 3, Extent(columnTop: -100.3, columnBottom: 500.7, lead: 74, tail: nil))
        let block = try #require(strip.blocks.first)
        #expect(block.top >= 0 && block.top < 1)
        #expect(block.origin == block.origin.rounded())
        #expect(strip.chapters == 3...3)
        #expect(strip.height == block.bottom)
    }

    @Test func appendingMovesNothing() throws {
        var strip = ScrollStrip()
        strip.reset(chapter: 3, complete(top: -0.4, bottom: 1000.3))
        let before = try #require(strip.block(chapter: 3))
        strip.append(chapter: 4, complete(top: -0.2, bottom: 500.5))
        #expect(strip.block(chapter: 3) == before)
        let added = try #require(strip.block(chapter: 4))
        #expect(added.top >= before.bottom && added.top < before.bottom + 1)
        #expect(added.origin == added.origin.rounded())
        #expect(strip.chapters == 3...4)
    }

    @Test func prependingShiftsByItsHeightAndTheTextStaysStill() throws {
        var strip = ScrollStrip()
        strip.reset(chapter: 5, complete(top: -12.6, bottom: 2400.2))
        var offset: CGFloat = 300
        let probe = try #require(screenY(strip, chapter: 5, columnY: 37.25, offset: offset))
        let shift = strip.prepend(chapter: 4, complete(top: -3.3, bottom: 1500.8))
        offset += shift
        #expect(shift == shift.rounded())
        #expect(shift > 1500)
        #expect(screenY(strip, chapter: 5, columnY: 37.25, offset: offset) == probe)
        let first = try #require(strip.blocks.first)
        #expect(first.chapter == 4)
        #expect(first.top >= 0 && first.top < 1)
        let second = try #require(strip.block(chapter: 5))
        #expect(second.top >= first.bottom && second.top < first.bottom + 1)
    }

    @Test func growthAboveShiftsByTheGrowth() {
        var strip = ScrollStrip()
        strip.reset(chapter: 2, Extent(columnTop: -100, columnBottom: 800, lead: nil, tail: nil))
        #expect(strip.update(chapter: 2, Extent(columnTop: -400, columnBottom: 800, lead: nil, tail: nil)) == 300)
        // Reaching the chapter's start adds the lead.
        #expect(strip.update(chapter: 2, Extent(columnTop: -400, columnBottom: 800, lead: 74, tail: nil)) == 74)
        #expect(strip.blocks.first?.top == 0)
    }

    @Test func growthBelowAndANewTailShiftNothing() throws {
        var strip = ScrollStrip()
        strip.reset(chapter: 2, Extent(columnTop: -100, columnBottom: 800, lead: 74, tail: nil))
        let origin = try #require(strip.blocks.first?.origin)
        #expect(strip.update(chapter: 2, Extent(columnTop: -100, columnBottom: 1600, lead: 74, tail: nil)) == 0)
        #expect(strip.update(chapter: 2, Extent(columnTop: -100, columnBottom: 1600, lead: 74, tail: 62)) == 0)
        #expect(strip.blocks.first?.origin == origin)
        #expect(strip.height == origin + 1600 + 62)
    }

    @Test func removingTheFirstShiftsBackByItsHeightAndTheLastByNothing() throws {
        var strip = ScrollStrip()
        strip.reset(chapter: 7, complete(bottom: 926))
        strip.append(chapter: 8, complete(bottom: 500))
        strip.append(chapter: 9, complete(bottom: 300))
        let height = try #require(strip.block(chapter: 7).map { $0.bottom - $0.top })
        let offset: CGFloat = 1500
        let probe = try #require(screenY(strip, chapter: 8, columnY: 20, offset: offset))
        let shift = strip.remove(chapter: 7)
        #expect(shift == -height)
        #expect(screenY(strip, chapter: 8, columnY: 20, offset: offset + shift) == probe)
        #expect(strip.remove(chapter: 9) == 0)
        #expect(strip.chapters == 8...8)
    }

    @Test func onlyTheEndsAreRemoved() {
        var strip = ScrollStrip()
        strip.reset(chapter: 1, complete(bottom: 100))
        strip.append(chapter: 2, complete(bottom: 100))
        strip.append(chapter: 3, complete(bottom: 100))
        let before = strip
        #expect(strip.remove(chapter: 2) == 0)
        #expect(strip == before)
    }

    @Test func nothingJoinsAnEdgeNotReached() {
        var strip = ScrollStrip()
        strip.reset(chapter: 4, Extent(columnTop: -50, columnBottom: 50, lead: nil, tail: nil))
        let before = strip
        #expect(strip.prepend(chapter: 3, complete(bottom: 100)) == 0)
        strip.append(chapter: 5, complete(bottom: 100))
        #expect(strip == before)
    }

    @Test func originsAndShiftsAreWholePoints() {
        var strip = ScrollStrip()
        strip.reset(chapter: 10, Extent(columnTop: -0.37, columnBottom: 812.91, lead: 74, tail: 61.5))
        var shifts: [CGFloat] = []
        shifts.append(strip.prepend(chapter: 9, Extent(columnTop: -7.13, columnBottom: 333.33, lead: 73.5, tail: 62.25)))
        strip.append(chapter: 11, Extent(columnTop: -1.01, columnBottom: 99.99, lead: 74.75, tail: 62))
        shifts.append(strip.update(chapter: 9, Extent(columnTop: -107.13, columnBottom: 333.33, lead: 73.5, tail: 62.25)))
        shifts.append(strip.remove(chapter: 9))
        for shift in shifts { #expect(shift == shift.rounded()) }
        for block in strip.blocks { #expect(block.origin == block.origin.rounded()) }
    }

    @Test func leadsAndTailsBelongToTheirBlock() throws {
        var strip = ScrollStrip()
        strip.reset(chapter: 0, complete(bottom: 500))
        strip.append(chapter: 1, complete(bottom: 500))
        let first = try #require(strip.block(chapter: 0))
        let second = try #require(strip.block(chapter: 1))
        // In the first's lead, in its tail, in the second's lead.
        #expect(strip.block(at: first.top + 10)?.chapter == 0)
        #expect(strip.block(at: first.bottom - 10)?.chapter == 0)
        #expect(strip.block(at: second.top + 10)?.chapter == 1)
        #expect(strip.block(at: -1) == nil)
        #expect(strip.block(at: second.bottom) == nil)
    }
}
