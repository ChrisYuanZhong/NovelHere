import CoreGraphics

/// The chapters the scrolling reader shows, as blocks one under the other in book order
/// (PLAN 4.5 Scroll, Scroll (Infinite)): each is a lead (the room above a chapter's first
/// line, so it is not under the Dynamic Island), the chapter's column as far as it is laid
/// out, and a tail (the room below its last line, above the home indicator). Strip y is the
/// scroll view's content y.
///
/// Pure arithmetic, so that keeping the text still is testable: every change above the
/// screen returns the distance the scroll view's offset moves by in the same pass, and the
/// text on screen does not move (`ReadingScrollView.shift(by:)`). Origins and shifts are
/// whole points, so slices stay on the pixel grid. The first block's top is in [0, 1), and
/// each block's top is less than a point below the bottom of the one above it.
///
/// A block's lead is nil until its column reaches the chapter's start, and its tail until
/// it reaches the end: nothing is put above a block without a lead or below one without a
/// tail, so only the first block grows upward and only the last downward.
struct ScrollStrip: Equatable {
    /// A block's size around its column's y = 0 (`ChapterColumn` coordinates).
    struct Extent: Equatable {
        var columnTop: CGFloat
        var columnBottom: CGFloat
        /// Nil until the column reaches its chapter's start.
        var lead: CGFloat?
        /// Nil until the column reaches its chapter's end.
        var tail: CGFloat?
    }

    struct Block: Equatable {
        let chapter: Int
        /// The strip y of its column's y = 0; a whole point.
        var origin: CGFloat
        var extent: Extent

        var top: CGFloat { origin + extent.columnTop - (extent.lead ?? 0) }
        var bottom: CGFloat { origin + extent.columnBottom + (extent.tail ?? 0) }

        /// Where a column y of its chapter is in the strip.
        func stripY(_ columnY: CGFloat) -> CGFloat {
            origin + columnY
        }
    }

    private(set) var blocks: [Block] = []

    /// The content's height.
    var height: CGFloat {
        blocks.last.map { max($0.bottom, 0) } ?? 0
    }

    var chapters: ClosedRange<Int>? {
        guard let first = blocks.first, let last = blocks.last else { return nil }
        return first.chapter...last.chapter
    }

    /// The block alone, its top at 0 (a jump, a new layout).
    mutating func reset(chapter: Int, _ extent: Extent) {
        blocks = [Block(chapter: chapter, origin: Self.origin(at: 0, extent), extent: extent)]
    }

    /// A block above the first, which must have a lead; returns the shift.
    mutating func prepend(chapter: Int, _ extent: Extent) -> CGFloat {
        guard let first = blocks.first else {
            reset(chapter: chapter, extent)
            return 0
        }
        guard first.extent.lead != nil, extent.tail != nil else { return 0 }
        let block = Block(chapter: chapter, origin: Self.origin(at: 0, extent), extent: extent)
        let shift = Self.origin(at: block.bottom, first.extent) - first.origin
        move(by: shift)
        blocks.insert(block, at: 0)
        return shift
    }

    /// A block below the last, which must have a tail. Nothing above moves.
    mutating func append(chapter: Int, _ extent: Extent) {
        guard let last = blocks.last else {
            reset(chapter: chapter, extent)
            return
        }
        guard last.extent.tail != nil, extent.lead != nil else { return }
        blocks.append(Block(chapter: chapter, origin: Self.origin(at: last.bottom, extent), extent: extent))
    }

    /// The block's column grew, or reached an end; returns the shift: the growth above the
    /// first block (its new lead included), 0 for growth below.
    mutating func update(chapter: Int, _ extent: Extent) -> CGFloat {
        guard let index = blocks.firstIndex(where: { $0.chapter == chapter }) else { return 0 }
        let oldBottom = blocks[index].bottom
        blocks[index].extent = extent
        var shift: CGFloat = 0
        if index == 0 {
            shift = (-blocks[0].top).rounded(.up)
            move(by: shift)
        }
        // Blocks below follow a bottom that moved otherwise than by the shift: never with
        // the window's own growth, which is only at the strip's ends.
        if blocks[index].bottom != oldBottom + shift {
            for below in blocks.indices.dropFirst(index + 1) {
                blocks[below].origin = Self.origin(at: blocks[below - 1].bottom, blocks[below].extent)
            }
        }
        return shift
    }

    /// Removes the first or the last block (any other is left); returns the shift, minus
    /// the first block's height when it was the first.
    mutating func remove(chapter: Int) -> CGFloat {
        guard let index = blocks.firstIndex(where: { $0.chapter == chapter }),
            index == 0 || index == blocks.count - 1
        else { return 0 }
        blocks.remove(at: index)
        guard index == 0, let first = blocks.first else { return 0 }
        let shift = (-first.top).rounded(.up)
        move(by: shift)
        return shift
    }

    func block(chapter: Int) -> Block? {
        blocks.first { $0.chapter == chapter }
    }

    /// The block at a strip y; leads and tails belong to their block, and the less than a
    /// point between two blocks to the lower one. Nil above the first block and below the
    /// last.
    func block(at y: CGFloat) -> Block? {
        guard let first = blocks.first, y >= first.top else { return nil }
        return blocks.first { y < $0.bottom }
    }

    private mutating func move(by shift: CGFloat) {
        guard shift != 0 else { return }
        for index in blocks.indices { blocks[index].origin += shift }
    }

    /// The whole-point origin that puts a block's top at `y` or less than a point below.
    private static func origin(at y: CGFloat, _ extent: Extent) -> CGFloat {
        (y - extent.columnTop + (extent.lead ?? 0)).rounded(.up)
    }
}
