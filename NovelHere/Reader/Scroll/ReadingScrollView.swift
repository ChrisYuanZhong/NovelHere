import QuartzCore
import UIKit

/// What the reading scroll view asks of its reader: the slices meeting a strip band, and a
/// slice view set up for one of them.
@MainActor
protocol ScrollTileSource: AnyObject {
    /// The slices whose frames (content coordinates) meet `band`, top to bottom.
    func slices(meeting band: Range<CGFloat>) -> [(key: ReadingScrollView.SliceKey, frame: CGRect)]

    /// Sets the view up to show the slice: anew for another slice, or its marks, colors
    /// and pictures for the same one. With `drawingNow`, a view left with nothing to show
    /// draws on the spot (`ScrollSliceView.show`).
    func configure(_ view: ScrollSliceView, for key: ReadingScrollView.SliceKey, drawingNow: Bool)
}

/// The scrolling reader's scroll view (PLAN 4.5 Scroll, Scroll (Infinite)): its content is
/// the strip of chapters (`ScrollStrip`), and it tiles it with slice views itself, made for
/// the slices on screen and half a screen beyond (`overscan`), and recycled as they leave,
/// so the text's cost does not grow with the chapter or the book.
///
/// Changes to the strip above the screen come with a shift (`shift(by:)`): the offset and
/// every slice move by the same whole number of points in the same pass, so nothing on
/// screen moves (the recentering of Apple's StreetScroller sample).
///
/// For VoiceOver it is one element that reads the lines in the band (`readingElement`).
final class ReadingScrollView: UIScrollView {
    /// A slice of a chapter's column in one layout: k is its index (`ColumnSliceRange`).
    struct SliceKey: Hashable {
        let chapter: Int
        let layout: Int
        let index: Int
    }

    weak var tiles: (any ScrollTileSource)?
    let readingElement = ScrollReadingElement()
    /// How far beyond the screen slices are made (`ScrollGeometry.overscanScreens` of it).
    var overscan: CGFloat = 0
    /// The slice views tiled now, by slice.
    private(set) var live: [SliceKey: ScrollSliceView] = [:]
    /// Views recycled for the next slices.
    private var spare: [ScrollSliceView] = []
    /// Slices drawn at once since the view was made (`tile`), for the reader's log.
    private(set) var drawnAtOnce = 0
    #if DEBUG
        /// Slice views set up anew, for the bench's "slices made in one frame".
        var slicesMade = 0
    #endif

    /// Spare views kept: about what a screen's worth of scrolling recycles.
    private static let keptSpares = 4

    init() {
        super.init(frame: .zero)
        readingElement.accessibilityContainer = self
        accessibilityElements = [readingElement]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ReadingScrollView is not decoded from archives")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        tile()
    }

    /// The slices meeting the screen and the overscan, each in a view: views of slices
    /// gone are recycled first, then the new slices take them. A slice set up where it is
    /// already on screen (a jump, a new layout, a fling past the overscan) is drawn at once,
    /// as a page is: drawn later, the screen would show the page without its text for a
    /// frame or more. Those made in the overscan, as scrolling brings them, draw off the
    /// main actor.
    func tile() {
        guard let tiles else { return }
        let band = (bounds.minY - overscan)..<(bounds.maxY + overscan)
        let wanted = tiles.slices(meeting: band)
        let keys = Set(wanted.map(\.key))
        for (key, view) in live where !keys.contains(key) {
            live[key] = nil
            recycle(view)
        }
        for (key, frame) in wanted {
            let onScreen = frame.intersects(bounds)
            if let view = live[key] {
                // A slice not final yet moved its edges as its column grew.
                if view.frame != frame {
                    view.frame = frame
                    tiles.configure(view, for: key, drawingNow: onScreen)
                }
                continue
            }
            let view = spare.popLast() ?? ScrollSliceView()
            view.frame = frame
            view.isHidden = false
            if view.superview !== self { insertSubview(view, at: 0) }
            live[key] = view
            tiles.configure(view, for: key, drawingNow: onScreen)
            if onScreen { drawnAtOnce += 1 }
            #if DEBUG
                slicesMade += 1
            #endif
        }
    }

    /// Moves the offset and every slice by `distance` in one pass, without animation, after
    /// a change to the strip above the screen; the caller sets the content size first.
    func shift(by distance: CGFloat) {
        guard distance != 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentOffset.y += distance
        for view in live.values { view.frame.origin.y += distance }
        CATransaction.commit()
    }

    /// Sets the matching slices' views up again: their marks, colors or pictures changed,
    /// or their slice did.
    func reconfigure(where matches: (SliceKey) -> Bool) {
        guard let tiles else { return }
        for (key, view) in live where matches(key) { tiles.configure(view, for: key, drawingNow: false) }
    }

    /// The slices on screen now.
    var visible: [SliceKey: ScrollSliceView] {
        live.filter { $0.value.frame.intersects(bounds) }
    }

    /// Lets go of every slice view off the screen and of their bitmaps (the app went to the
    /// background, or memory runs short); they are made again as the text scrolls.
    func recycleOffscreen() {
        for (key, view) in live where !view.frame.intersects(bounds) {
            live[key] = nil
            view.clear()
            view.removeFromSuperview()
        }
        for view in spare { view.removeFromSuperview() }
        spare = []
    }

    private func recycle(_ view: ScrollSliceView) {
        view.clear()
        view.isHidden = true
        if spare.count < Self.keptSpares {
            spare.append(view)
        } else {
            view.removeFromSuperview()
        }
    }
}
