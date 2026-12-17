import CoreGraphics

/// Which chapters the scrolling reader keeps in its strip (PLAN 4.5: Scroll (Infinite) lays
/// out only the chapters near the reading place, never the whole book). Pure policy over
/// the strip and the screen; the reader carries the steps out (`ScrollReaderController+Window`).
///
/// - Scroll (Infinite): the chapter above is joined while the first block's top is within
///   `prefetchScreens` of the screen's top, and the one below likewise, so short chapters
///   keep joining until that much is covered. A block wholly more than `releaseScreens` away
///   goes, never the place's chapter, and only at rest: during a fling the strip only grows,
///   except that at `maximumBlocks` a block at the far end makes room (below).
/// - Scroll: the same within the place's chapter and the parts joined to it (`ChapterJoins`,
///   a TXT stretch cut into parts), so such a stretch reads as one chapter; usually that is
///   the place's chapter alone. Blocks outside it go at once. The chapters either side are
///   warmed (their text and whole column made ahead into the caches), so moving to one is
///   instant.
///
/// At the cap, the end that lacks more of its reach takes a chapter, and the block at the
/// other end goes, only while that other end then still lacks less than this one did: the
/// larger shortfall shrinks with every exchange, so the window settles however short the
/// chapters are, instead of trading the same two chapters back and forth.
///
/// No step names a chapter being prepared: its text is being read, or its column does not
/// reach the edge it joins at yet.
enum ScrollWindow {
    static let prefetchScreens: CGFloat = 3
    static let releaseScreens: CGFloat = 6
    static let maximumBlocks = 12

    enum Step: Equatable {
        /// Join this chapter above the first block (the reader shifts the offset).
        case prepend(Int)
        /// Join this chapter below the last block.
        case append(Int)
        /// Take this chapter's block out; steps are ordered so it is the first or the last.
        case release(Int)
        /// Make this chapter's text and column ready without showing it.
        case warm(Int)
    }

    /// - Parameters:
    ///   - visible: the strip range on screen, or where a fling is predicted to land.
    ///   - screen: the screen's height.
    ///   - place: the chapter of the reader's place; its block never goes.
    ///   - continuous: Scroll (Infinite); else Scroll.
    ///   - stretch: in Scroll, the chapters read as the place's chapter (it and the parts
    ///     joined to it); nil for the place's chapter alone.
    static func steps(
        strip: ScrollStrip, visible: Range<CGFloat>, screen: CGFloat, place: Int, chapterCount: Int,
        continuous: Bool, stretch: ClosedRange<Int>? = nil, atRest: Bool, preparing: Set<Int>
    ) -> [Step] {
        let blocks = strip.blocks
        guard !blocks.isEmpty else { return [] }
        let kept = continuous ? nil : (stretch ?? place...place)
        var steps: [Step] = []
        // The blocks left, after the releases from either end inward.
        var low = 0
        var high = blocks.count - 1
        if let kept, blocks.contains(where: { kept.contains($0.chapter) }) {
            while blocks[low].chapter < kept.lowerBound {
                steps.append(.release(blocks[low].chapter))
                low += 1
            }
            while blocks[high].chapter > kept.upperBound {
                steps.append(.release(blocks[high].chapter))
                high -= 1
            }
        }
        if atRest {
            let distance = releaseScreens * screen
            while low < high, blocks[low].chapter != place, blocks[low].bottom < visible.lowerBound - distance {
                steps.append(.release(blocks[low].chapter))
                low += 1
            }
            while high > low, blocks[high].chapter != place, blocks[high].top > visible.upperBound + distance {
                steps.append(.release(blocks[high].chapter))
                high -= 1
            }
        }
        // While the book's chapter count is not known (0), nothing joins below.
        let lowest = kept?.lowerBound ?? 0
        let end = chapterCount > 0 ? min((kept?.upperBound ?? .max - 1) + 1, chapterCount) : blocks[high].chapter + 1
        steps += growth(
            Array(blocks[low...high]), visible: visible, screen: screen, place: place, joinable: lowest..<max(end, lowest),
            preparing: preparing)
        if let kept {
            for neighbor in [kept.lowerBound - 1, kept.upperBound + 1]
            where neighbor >= 0 && neighbor < chapterCount && !preparing.contains(neighbor) {
                steps.append(.warm(neighbor))
            }
        }
        return steps
    }

    /// Stopping auto-scroll midway across a chapter boundary must not pull the
    /// previous chapter back into view. Release each neighbor once it leaves the screen.
    static func keepingVisible(
        in strip: ScrollStrip, visible: Range<CGFloat>, stretch: ClosedRange<Int>
    ) -> ClosedRange<Int> {
        var kept = stretch
        for block in strip.blocks where block.bottom > visible.lowerBound && block.top < visible.upperBound {
            kept = min(kept.lowerBound, block.chapter)...max(kept.upperBound, block.chapter)
        }
        return kept
    }

    /// The chapters to join at either end of `blocks` while its ends are short of the reach,
    /// within `joinable`; at the cap, one exchange.
    private static func growth(
        _ blocks: [ScrollStrip.Block], visible: Range<CGFloat>, screen: CGFloat, place: Int, joinable: Range<Int>,
        preparing: Set<Int>
    ) -> [Step] {
        guard let first = blocks.first, let last = blocks.last else { return [] }
        let reach = prefetchScreens * screen
        // How far each end is short of the reach (more than 0: it grows).
        let lackAbove = reach - (visible.lowerBound - first.top)
        let lackBelow = reach - (last.bottom - visible.upperBound)
        let above = first.chapter - 1
        let below = last.chapter + 1
        let growsAbove = first.extent.lead != nil && joinable.contains(above) && lackAbove > 0 && !preparing.contains(above)
        let growsBelow = last.extent.tail != nil && joinable.contains(below) && lackBelow > 0 && !preparing.contains(below)

        var steps: [Step] = []
        var room = maximumBlocks - blocks.count
        if growsAbove, room > 0 {
            steps.append(.prepend(above))
            room -= 1
        }
        if growsBelow, room > 0 {
            steps.append(.append(below))
            room -= 1
        }
        guard steps.isEmpty, blocks.count > 1 else { return steps }
        // At the cap: the first block goes for the chapter below when the top then still
        // lacks less than the bottom does now, and likewise the other way.
        let top = blocks[0]
        let bottom = blocks[blocks.count - 1]
        if growsBelow, isReleasable(top, visible: visible, place: place),
            reach - (visible.lowerBound - blocks[1].top) < lackBelow
        {
            return [.release(top.chapter), .append(below)]
        }
        if growsAbove, isReleasable(bottom, visible: visible, place: place),
            reach - (blocks[blocks.count - 2].bottom - visible.upperBound) < lackAbove
        {
            return [.release(bottom.chapter), .prepend(above)]
        }
        return []
    }

    /// A block may make room at the cap: not the place's, and wholly off the visible range.
    private static func isReleasable(_ block: ScrollStrip.Block, visible: Range<CGFloat>, place: Int) -> Bool {
        block.chapter != place && (block.bottom <= visible.lowerBound || block.top >= visible.upperBound)
    }
}
