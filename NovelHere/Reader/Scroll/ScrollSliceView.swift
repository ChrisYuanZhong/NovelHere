import ReaderLayout
import UIKit

/// One slice of the scrolling reader's text (`ColumnSlice`, a few hundred points of a
/// chapter's column): its lines over its marks, with its pictures once decoded, on a
/// transparent background. The theme's color and picture are the reader's backdrop, which
/// stays put while the text moves. `ReadingScrollView` tiles and recycles these.
///
/// The slice is laid out and rasterized off the main actor into an image that becomes the
/// layer's contents (design risk 2): drawing it on the main thread took about 5 ms a slice,
/// and up to 20 ms when a picture arrived (the scroll bench, simulator), over a 120 Hz
/// frame. Marks, colors and pictures that change render it again; the image shown stays
/// until the new one is ready. A new render cancels the one before it, so renders not
/// started yet are skipped once their slice has moved on (a scrub crossing many screens).
/// The exception is a slice that has to be on screen at once with nothing shown yet (a
/// jump, a new layout): it is drawn on the main actor, as a page is, so no frame shows the
/// page without its text. The `ColumnSlice` for hit testing and the menu's rects is made on
/// the main actor only when asked for.
final class ScrollSliceView: UIView {
    /// What the view shows: a slice of a chapter's column, laid out for a page spec.
    nonisolated struct Content: Sendable {
        let text: ChapterText
        let column: ChapterColumn
        let range: ColumnSliceRange
        let spec: PageSpec
    }

    /// A slice drawn in new colors before they show (`recolored`), from what the view showed at
    /// its render `count`.
    struct Recolored {
        fileprivate let image: CGImage
        fileprivate let count: Int
    }

    private(set) var content: Content?
    private(set) var marks = PageMarks()
    private(set) var markColors: ReaderMarkColors?
    /// The slice's pictures decoded so far, by name (`PagePicture.name`).
    private(set) var pictures: [String: CGImage] = [:]
    private var madeSlice: ColumnSlice?
    private var rendering: Task<Void, Never>?
    /// Counts the renders asked for: only the latest one's image is shown.
    private var renderCount = 0

    /// Decodes the slice's pictures; replaced when the view shows another slice.
    var picturesLoad: Task<Void, Never>? {
        willSet { picturesLoad?.cancel() }
    }

    #if DEBUG
        /// The bench (`ScrollBench`) times a jump to the first slice shown.
        static var drawnHook: ((ScrollSliceView) -> Void)?
        /// For the bench's scrub phase: renders started off the main actor, those skipped as
        /// canceled before drawing, and slices drawn on the main actor.
        static var rendersStarted = 0
        static var rendersSkipped = 0
        static var rendersNow = 0
    #endif

    init() {
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        // The sentence read aloud is underlined under these (`ReaderMarkColors`).
        registerForTraitChanges([UITraitAccessibilityContrast.self]) { (view: ScrollSliceView, _) in
            view.render()
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(differentiationChanged),
            name: UIAccessibility.differentiateWithoutColorDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ScrollSliceView is not decoded from archives")
    }

    isolated deinit {
        picturesLoad?.cancel()
        rendering?.cancel()
    }

    @objc private func differentiationChanged() {
        render()
    }

    /// The slice laid out on the main actor, for hit testing and highlight rects.
    var slice: ColumnSlice? {
        if madeSlice == nil, let content {
            madeSlice = ColumnSlice(text: content.text, column: content.column, slice: content.range, spec: content.spec)
        }
        return madeSlice
    }

    /// Shows another slice, and its pictures anew. What showed goes at once, unless it is the
    /// same slice (made final as its column grew, or set in new colors), which stays until
    /// the new image is ready. A view shows one slice key while it is live, so the same index
    /// and band are the same chapter's. With `drawingNow`, a view left showing nothing draws
    /// on the main actor before returning, so the next frame has its text.
    func show(_ content: Content, marks: PageMarks, colors: ReaderMarkColors?, drawingNow: Bool = false) {
        let isSameBand = self.content.map { $0.range.index == content.range.index && $0.range.band == content.range.band }
            ?? false
        picturesLoad = nil
        self.content = content
        madeSlice = nil
        // The same band's pictures are the same pictures: they do not blink out and in.
        if !isSameBand { pictures = [:] }
        self.marks = marks
        markColors = colors
        if !isSameBand { layer.contents = nil }
        if drawingNow, layer.contents == nil {
            renderNow()
        } else {
            render()
        }
    }

    /// The marks or their colors, rendered again when they changed.
    func setMarks(_ marks: PageMarks, colors: ReaderMarkColors?) {
        guard marks != self.marks || colors != markColors else { return }
        self.marks = marks
        markColors = colors
        render()
    }

    /// The slice drawn off the main actor in the new colors of its chapter (`text`), not shown
    /// yet: a change of colors shows the page's and every visible slice's together
    /// (`ScrollReaderController.recolor`). Nil for a view showing nothing.
    func recolored(as text: ChapterText, colors: ReaderMarkColors?) async -> Recolored? {
        guard let content else { return nil }
        let count = renderCount
        let new = Content(text: text, column: content.column, range: content.range, spec: content.spec)
        let image = await Self.rendered(
            new, highlights: highlights(colors), pictures: pictures, scale: traitCollection.displayScale)
        return image.map { Recolored(image: $0, count: count) }
    }

    /// Shows the slice in new colors: `ready` when nothing of it changed since that was drawn;
    /// else drawn now where it is on screen (the old colors do not go with the new page), and
    /// off the main actor where it is not.
    func recolor(as text: ChapterText, colors: ReaderMarkColors?, ready: Recolored?, isOnScreen: Bool) {
        guard let content else { return }
        self.content = Content(text: text, column: content.column, range: content.range, spec: content.spec)
        madeSlice = nil
        markColors = colors
        if let ready, ready.count == renderCount {
            rendering?.cancel()
            renderCount += 1
            setImage(ready.image, scale: traitCollection.displayScale)
        } else if isOnScreen {
            renderNow()
        } else {
            render()
        }
    }

    func addPicture(_ image: CGImage, named name: String) {
        guard pictures[name] !== image else { return }
        pictures[name] = image
        render()
    }

    /// Shows nothing and lets go of its image (a recycled view).
    func clear() {
        picturesLoad = nil
        rendering?.cancel()
        renderCount += 1
        content = nil
        madeSlice = nil
        pictures = [:]
        marks = PageMarks()
        layer.contents = nil
    }

    /// Renders the slice off the main actor and shows the image once it is the latest; the
    /// render before it, now stale, is canceled.
    private func render() {
        guard let content else { return }
        rendering?.cancel()
        renderCount += 1
        let count = renderCount
        let highlights = self.highlights(markColors)
        let pictures = pictures
        let scale = traitCollection.displayScale
        #if DEBUG
            Self.rendersStarted += 1
        #endif
        rendering = Task { [weak self] in
            let image = await Self.rendered(content, highlights: highlights, pictures: pictures, scale: scale)
            #if DEBUG
                if image == nil, Task.isCancelled { Self.rendersSkipped += 1 }
            #endif
            guard let self, count == renderCount else { return }
            setImage(image, scale: scale)
        }
    }

    /// Renders the slice on the main actor and shows it: the screen would otherwise show
    /// nothing where it is.
    private func renderNow() {
        guard let content else { return }
        rendering?.cancel()
        renderCount += 1
        #if DEBUG
            Self.rendersNow += 1
        #endif
        let scale = traitCollection.displayScale
        setImage(Self.image(of: content, highlights: highlights(markColors), pictures: pictures, scale: scale), scale: scale)
    }

    /// The marks as the page draws them, in this theme's colors and the system's settings.
    private func highlights(_ colors: ReaderMarkColors?) -> [PageHighlight] {
        colors.map {
            marks.highlights($0, underlinesListening: ReaderMarkColors.underlinesListening(in: traitCollection))
        } ?? []
    }

    private func setImage(_ image: CGImage?, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contentsScale = scale
        layer.contents = image
        CATransaction.commit()
        #if DEBUG
            Self.drawnHook?(self)
        #endif
    }

    @concurrent
    private nonisolated static func rendered(
        _ content: Content, highlights: [PageHighlight], pictures: [String: CGImage], scale: CGFloat
    ) async -> CGImage? {
        image(of: content, highlights: highlights, pictures: pictures, scale: scale)
    }

    /// The slice drawn into a transparent bitmap at `scale`, y downward as in a view; nothing
    /// for a render canceled before it drew.
    private nonisolated static func image(
        of content: Content, highlights: [PageHighlight], pictures: [String: CGImage], scale: CGFloat
    ) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let slice = ColumnSlice(text: content.text, column: content.column, slice: content.range, spec: content.spec)
        let width = Int((slice.size.width * scale).rounded(.up))
        let height = Int((slice.size.height * scale).rounded(.up))
        guard width > 0, height > 0, !Task.isCancelled, let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        slice.draw(in: context, highlights: highlights, pictures: pictures)
        return context.makeImage()
    }
}
