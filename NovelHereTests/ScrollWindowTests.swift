import CoreGraphics
import Testing
@testable import NovelHere

/// Which chapters the scrolling reader keeps in its strip.
struct ScrollWindowTests {
    private let screen: CGFloat = 874

    /// Whole chapters of `height` each (lead and tail included), from `first` on.
    private func strip(_ chapters: ClosedRange<Int>, height: CGFloat) -> ScrollStrip {
        var strip = ScrollStrip()
        let extent = ScrollStrip.Extent(columnTop: 0, columnBottom: height - 136, lead: 74, tail: 62)
        for chapter in chapters {
            if chapter == chapters.lowerBound {
                strip.reset(chapter: chapter, extent)
            } else {
                strip.append(chapter: chapter, extent)
            }
        }
        return strip
    }

    private func steps(
        _ strip: ScrollStrip, at offset: CGFloat, place: Int, count: Int = 100, continuous: Bool = true,
        stretch: ClosedRange<Int>? = nil, atRest: Bool = false, preparing: Set<Int> = []
    ) -> [ScrollWindow.Step] {
        ScrollWindow.steps(
            strip: strip, visible: offset..<(offset + screen), screen: screen, place: place, chapterCount: count,
            continuous: continuous, stretch: stretch, atRest: atRest, preparing: preparing)
    }

    /// Carries the steps out as the reader does, pass after pass, until there are none (at
    /// most `passes`); returns the strip changes made, or nil when the steps never ran out.
    private func apply(
        to strip: inout ScrollStrip, offset: inout CGFloat, extent: (Int) -> ScrollStrip.Extent, count: Int,
        continuous: Bool = true, stretch: ClosedRange<Int>? = nil, passes: Int = 12
    ) -> Int? {
        var changes = 0
        for _ in 0..<passes {
            let place = strip.block(at: offset + 62)?.chapter ?? strip.blocks[0].chapter
            let steps = steps(strip, at: offset, place: place, count: count, continuous: continuous, stretch: stretch)
            if steps.allSatisfy({ if case .warm = $0 { true } else { false } }) { return changes }
            for step in steps {
                switch step {
                case .prepend(let chapter): offset += strip.prepend(chapter: chapter, extent(chapter))
                case .append(let chapter): strip.append(chapter: chapter, extent(chapter))
                case .release(let chapter): offset += strip.remove(chapter: chapter)
                case .warm: continue
                }
                changes += 1
            }
        }
        return nil
    }

    @Test func stoppingAutoScrollKeepsOnlyNeighborsStillOnScreen() {
        let strip = strip(0...3, height: 1000)
        #expect(ScrollWindow.keepingVisible(in: strip, visible: 1700..<2500, stretch: 1...1) == 1...2)
        #expect(ScrollWindow.keepingVisible(in: strip, visible: 1700..<2500, stretch: 2...2) == 1...2)
        #expect(ScrollWindow.keepingVisible(in: strip, visible: 2000..<2800, stretch: 2...2) == 2...2)
        #expect(ScrollWindow.keepingVisible(in: strip, visible: 1200..<2000, stretch: 1...1) == 1...1)
    }

    @Test func theChapterAboveJoinsWithinThreeScreens() {
        let strip = strip(5...5, height: 10_000)
        #expect(steps(strip, at: 100, place: 5) == [.prepend(4)])
        #expect(steps(strip, at: 3 * screen - 1, place: 5) == [.prepend(4)])
        #expect(steps(strip, at: 3 * screen + 1, place: 5) == [])
    }

    @Test func theChapterBelowJoinsWithinThreeScreens() {
        let strip = strip(5...5, height: 10_000)
        let bottom = strip.height - screen
        #expect(steps(strip, at: bottom, place: 5) == [.append(6)])
        #expect(steps(strip, at: bottom - 3 * screen + 1, place: 5) == [.append(6)])
        #expect(steps(strip, at: bottom - 3 * screen - 1, place: 5) == [])
    }

    @Test func nothingJoinsABlockWithoutALeadOrATail() {
        var strip = ScrollStrip()
        strip.reset(chapter: 5, ScrollStrip.Extent(columnTop: -500, columnBottom: 500, lead: nil, tail: nil))
        #expect(steps(strip, at: 0, place: 5) == [])
    }

    @Test func nothingJoinsPastTheBooksEnds() {
        #expect(steps(strip(0...0, height: 500), at: 0, place: 0, count: 1) == [])
        #expect(steps(strip(0...0, height: 500), at: 0, place: 0, count: 2) == [.append(1)])
        #expect(steps(strip(9...9, height: 500), at: 0, place: 9, count: 10) == [.prepend(8)])
    }

    /// Chapters shorter than the screen keep joining until the cap, and no block in view
    /// ever goes.
    @Test func shortChaptersFillUpToTheCap() {
        let extent = ScrollStrip.Extent(columnTop: 0, columnBottom: 20, lead: 40, tail: 40)
        var strip = ScrollStrip()
        strip.reset(chapter: 20, extent)
        var offset: CGFloat = 0
        var most = 1
        for _ in 0..<40 {
            let steps = steps(strip, at: offset, place: 20)
            guard !steps.isEmpty else { break }
            for step in steps {
                switch step {
                case .prepend(let chapter): offset += strip.prepend(chapter: chapter, extent)
                case .append(let chapter): strip.append(chapter: chapter, extent)
                case .release(let chapter):
                    let block = strip.block(chapter: chapter)
                    #expect(block.map { $0.bottom <= offset || $0.top >= offset + screen } == true)
                    offset += strip.remove(chapter: chapter)
                case .warm: Issue.record("No warming in Scroll (Infinite)")
                }
            }
            most = max(most, strip.blocks.count)
            #expect(strip.blocks.count <= ScrollWindow.maximumBlocks)
        }
        #expect(most == ScrollWindow.maximumBlocks)
        #expect(strip.block(chapter: 20) != nil)
    }

    /// Chapters too short for twelve to cover the reach both ways (poems, short front
    /// matter): the window settles and stays settled, and follows a scroll with a change or
    /// two a frame, never trading the same chapters back and forth.
    @Test(arguments: [186, 236, 336, 436] as [CGFloat])
    func atTheCapTheWindowSettles(blockHeight: CGFloat) throws {
        let extent = { (_: Int) in ScrollStrip.Extent(columnTop: 0, columnBottom: blockHeight - 136, lead: 74, tail: 62) }
        var strip = ScrollStrip()
        strip.reset(chapter: 150, extent(150))
        var offset: CGFloat = 0
        #expect(apply(to: &strip, offset: &offset, extent: extent, count: 400, passes: 200) != nil)
        #expect(strip.blocks.count == ScrollWindow.maximumBlocks)
        #expect(apply(to: &strip, offset: &offset, extent: extent, count: 400) == 0)
        var most = 0
        for frame in 0..<600 {
            offset += frame < 300 ? 20 : -20
            let changes = try #require(apply(to: &strip, offset: &offset, extent: extent, count: 400))
            most = max(most, changes)
            #expect(strip.blocks.count <= ScrollWindow.maximumBlocks)
            // The screen stays inside the strip.
            #expect(strip.blocks[0].top <= offset && strip.height >= offset + screen)
        }
        #expect(most <= 4)
    }

    @Test func blocksBeyondSixScreensGoAtRestOnly() {
        let strip = strip(3...5, height: 10_000)
        let offset: CGFloat = 25_000
        #expect(steps(strip, at: offset, place: 5, atRest: false).contains(.release(3)) == false)
        #expect(steps(strip, at: offset, place: 5, atRest: true).contains(.release(3)))
        // Chapter 4 ends within six screens of the screen's top.
        #expect(steps(strip, at: offset, place: 5, atRest: true).contains(.release(4)) == false)
    }

    @Test func thePlacesChapterNeverGoes() {
        let strip = strip(3...5, height: 10_000)
        #expect(steps(strip, at: 25_000, place: 3, atRest: true).contains(.release(3)) == false)
    }

    @Test func blocksBelowGoFromTheBottomUp() {
        let strip = strip(3...6, height: 10_000)
        #expect(steps(strip, at: 4_000, place: 3, atRest: true) == [.release(6), .release(5)])
    }

    @Test func atTheCapMidFlingTheFarthestBlockGoes() {
        let strip = strip(10...21, height: 1_000)
        #expect(strip.blocks.count == ScrollWindow.maximumBlocks)
        #expect(steps(strip, at: 500, place: 10) == [.release(21), .prepend(9)])
        let bottom = strip.height - screen
        #expect(steps(strip, at: bottom, place: 21) == [.release(10), .append(22)])
    }

    @Test func atTheCapABlockInViewStays() {
        let strip = strip(10...21, height: 70)
        #expect(steps(strip, at: 0, place: 10) == [])
    }

    @Test func scrollWarmsTheNeighborsAndKeepsThePlacesChapterAlone() {
        let three = strip(3...5, height: 1_000)
        #expect(steps(three, at: 1_200, place: 4, continuous: false) == [.release(3), .release(5), .warm(3), .warm(5)])
        #expect(steps(three, at: 0, place: 3, continuous: false) == [.release(5), .release(4), .warm(2), .warm(4)])
        #expect(steps(strip(0...0, height: 1_000), at: 0, place: 0, count: 1, continuous: false) == [])
    }

    /// Scroll reads a TXT chapter cut into parts as one chapter: its parts join as in
    /// Scroll (Infinite), the chapters either side of it are warmed, and blocks outside it go.
    @Test func scrollJoinsThePartsOfTheStretch() {
        let parts = strip(4...4, height: 1_000)
        #expect(steps(parts, at: 0, place: 4, continuous: false, stretch: 3...6) == [.prepend(3), .append(5), .warm(2), .warm(7)])
        #expect(steps(parts, at: 0, place: 4, continuous: false, stretch: 4...6) == [.append(5), .warm(3), .warm(7)])
        let wider = strip(2...7, height: 1_000)
        #expect(steps(wider, at: 2_500, place: 4, continuous: false, stretch: 3...6)
            == [.release(2), .release(7), .warm(2), .warm(7)])
    }

    @Test func noStepNamesAChapterBeingPrepared() {
        let strip = strip(5...5, height: 1_000)
        #expect(steps(strip, at: 0, place: 5, preparing: [4, 6]) == [])
        #expect(steps(strip, at: 0, place: 5, preparing: [4]) == [.append(6)])
        #expect(steps(strip, at: 0, place: 5, continuous: false, preparing: [4]) == [.warm(6)])
    }
}
