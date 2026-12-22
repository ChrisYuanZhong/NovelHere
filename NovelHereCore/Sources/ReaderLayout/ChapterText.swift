import CoreGraphics
import CoreModel
import CoreText
import Foundation
import ImageIO

/// One chapter of the internal model (PLAN 4.1: display text, style runs, image
/// attachments) as attributed text in the reader's type (PLAN 4.5): what the paged reader
/// paginates (`PageLayoutEngine`) and draws (`PageFrame`), and the scrolling reader lays out
/// as one column (`ColumnLayoutEngine`) and draws in slices (`ColumnSlice`), with CoreText's
/// attributes (see PlatformText.swift).
///
/// The characters are the display text's, unchanged, so every UTF-16 offset of a position,
/// a highlight or a sentence points at the same character on a page. Pictures are not in the
/// string: their space depends on the page, so the layout adds it (`LayoutString`).
///
/// A chapter holds its pictures' names and sizes only, never their bitmaps: a page draws the
/// pictures it shows (`PageFrame.pictures`), decoded by whoever draws it, so the memory
/// decoded pictures take is bounded by the pages on screen, not by the chapters kept. The
/// sizes come from the image files' headers (`imagePixelSize`), without decoding.
///
/// Built off the main actor (a chapter can be over 100,000 characters) and then only read:
/// every stored value is immutable, and so are the string's attribute values (`CTFont`,
/// which CoreText documents as safe to use from several threads at once, `CGColor`,
/// immutable paragraph styles and colors). That is why it may be shared between the
/// paginator's task and the main actor.
public final class ChapterText: @unchecked Sendable {
    /// What a layout of this text depends on besides the page: the text itself, by hash,
    /// its style runs that move a character, and everything of the appearance that does
    /// (the Book Formatting switch included). The theme (colors only), Increase Contrast
    /// (the book's colors only), keep-screen-on and the page turn are left out, so changing
    /// them reuses the pages and the scrolling column (`ColumnLayoutEngine`): all five page
    /// turns, Scroll and Scroll (Infinite) included, set the text alike at the page's text
    /// width.
    struct LayoutKey: Hashable, Sendable {
        let textHash: String
        /// The runs that set the text (`ChapterText.layoutRunsHash`): the same text's runs
        /// recomputed for a book already on the shelf (decision 70) are another layout.
        let runsHash: Int
        let appearance: ReaderAppearance
        let fontScale: Double
        /// The face the appearance's font came to (`TextStyle.fontName`), Bold Text's
        /// heavier face included.
        let fontName: String
        let language: String?
        /// Pixel sizes of the pictures, by placeholder offset.
        let imageSizes: [Int: CGSize]
    }

    /// The display text with its attributes.
    public let string: NSAttributedString
    /// The display text (`ChapterContent.text`).
    public let text: String
    /// The pictures, by the UTF-16 offset of their U+FFFC placeholder. An attachment whose
    /// picture is missing takes no room and is not here.
    public let pictures: [Int: ChapterPicture]
    /// The language the chapter is set for (`TextLanguage`): the book's, or for a book that
    /// declares none, Chinese when the chapter is.
    public let language: String?
    let layoutKey: LayoutKey
    /// The theme's page color, drawn behind the text.
    public let backgroundColor: CGColor

    let style: TextStyle
    /// Every attachment whose placeholder is in place, in text order.
    let attachments: [PlacedAttachment]
    /// The book's set-off blocks (`BookFormatting`), drawn behind the text, in text order;
    /// none while the appearance does not show the book's formatting.
    let blocks: [BlockDecoration]
    /// The paragraphs the book's blocks inset, sorted and joined: in a narrow column their
    /// insets and first-line indent are scaled down (`blockScale(columnWidth:)`).
    let insetParagraphs: [Range<Int>]
    /// The most of a column one of `insetParagraphs` takes beside its text, in points: the
    /// insets of the blocks it is in, on both sides, and its first-line indent.
    let blockReach: CGFloat
    /// Where the book's strikethroughs are (`readerStrikethrough`), sorted and joined: the
    /// lines a page draws them on.
    let strikethroughs: [Range<Int>]
    /// Where the book's colors other than grays are (`readerBookColor`), sorted and joined:
    /// the text a mark over it draws again, fitted to the mark (`PageFrame`).
    let bookColors: [Range<Int>]
    /// The sentences `SentenceSplitter` makes of `text`: the listening side's own
    /// (`PreparedChapter.sentences` has the same ranges).
    let sentences: [Sentence]
    let paragraphs: ParagraphIndex

    /// The UTF-16 length of the text.
    public var length: Int { string.length }

    /// - Parameters:
    ///   - appearance: the reader's appearance; its font, size, spacings, indent and
    ///     justification set the text.
    ///   - palette: the theme's colors (`ReaderTheme.palette` of the resolved theme).
    ///   - fontScale: multiplies the appearance's size (and with it the spacings, which are
    ///     in em).
    ///   - language: the book's language (`BookMetadata.language`); nil, or a tag of no known
    ///     language, lets the chapter's own characters decide (`TextLanguage`).
    ///   - pictureSizes: the pixel sizes of the chapter's pictures by
    ///     `ChapterContent.Attachment.resourceName`, as `imagePixelSize` reads them; an
    ///     attachment without one takes no room.
    ///   - boldText: the system's Bold Text is on: the body is set one weight heavier.
    ///   - increasedContrast: the system's Increase Contrast is on: the book's colors are
    ///     fitted to 7:1 on the page rather than 4.5:1 (`BookColorFitting`).
    public init(
        content: ChapterContent, appearance: ReaderAppearance, palette: ReaderPalette, fontScale: Double = 1,
        language: String? = nil, pictureSizes: [String: CGSize] = [:], boldText: Bool = false,
        increasedContrast: Bool = false
    ) {
        let language = TextLanguage.resolved(declared: language, text: content.text)
        let style = TextStyle(
            appearance: appearance, palette: palette, fontScale: fontScale, language: language, boldText: boldText,
            increasedContrast: increasedContrast)
        let built = ChapterStringBuilder(content: content, style: style, pictureSizes: pictureSizes)
        string = built.string
        text = content.text
        self.language = language
        self.style = style
        attachments = built.attachments
        blocks = built.blocks
        insetParagraphs = built.insetParagraphs
        blockReach = built.blockReach
        strikethroughs = built.strikethroughs
        bookColors = built.bookColors
        paragraphs = built.paragraphs
        pictures = built.attachments.reduce(into: [:]) { result, attachment in
            if let image = attachment.image { result[attachment.offset] = image.picture }
        }
        sentences = SentenceSplitter().sentences(in: content.text)
        backgroundColor = palette.background.cgColor
        var layoutAppearance = appearance
        layoutAppearance.themes = ReaderThemes()
        layoutAppearance.keepsScreenOn = false
        layoutAppearance.pageTurn = .slide
        layoutKey = LayoutKey(
            textHash: StableHash.sha256Hex(content.text),
            runsHash: Self.layoutRunsHash(content.styleRuns, showsBookFormatting: appearance.showsBookFormatting),
            appearance: layoutAppearance, fontScale: fontScale, fontName: style.fontName, language: language,
            imageSizes: pictures.mapValues(\.pixelSize))
    }

    /// The most of a column the book's blocks take beside their text, with the first-line
    /// indent inside them.
    static let maximumBlockShare: CGFloat = 0.5

    /// How much of their insets the book's blocks keep in a column `width` wide, and of the
    /// first-line indent inside them: all, or as much as keeps the deepest block's insets and
    /// indent to `maximumBlockShare` of the column (three quotations one in another at 40 pt
    /// in a phone's column would take more than all of it). The same for every block of the
    /// chapter; the layout's strings (`LayoutString`, `PageFrame`) and the blocks' shapes
    /// (`PageFrame.blockShapes`) all take it.
    func blockScale(columnWidth width: CGFloat) -> CGFloat {
        guard blockReach > 0, width > 0 else { return 1 }
        return min(1, width * Self.maximumBlockShare / blockReach)
    }

    /// Sets the paragraphs of `insetParagraphs` in `string`, which holds the chapter's text
    /// from `start` on with its attributes, at `scale` of their insets and first-line indent
    /// (`blockScale(columnWidth:)`); nothing at 1.
    func scaleBlockInsets(in string: NSMutableAttributedString, from start: Int, scale: CGFloat) {
        guard scale < 1, !insetParagraphs.isEmpty else { return }
        let end = start + string.length
        // The first paragraph that ends after `start`.
        var low = 0
        var high = insetParagraphs.count
        while low < high {
            let middle = (low + high) / 2
            if insetParagraphs[middle].upperBound <= start { low = middle + 1 } else { high = middle }
        }
        var scaled: [ObjectIdentifier: PlatformParagraphStyle] = [:]
        for paragraph in insetParagraphs[low...] {
            if paragraph.lowerBound >= end { break }
            let local = (max(paragraph.lowerBound, start) - start)..<(min(paragraph.upperBound, end) - start)
            string.enumerateAttribute(.paragraphStyle, in: NSRange(local)) { value, range, _ in
                guard let style = value as? PlatformParagraphStyle else { return }
                let made = scaled[ObjectIdentifier(style)] ?? BookFormatting.scaled(style, by: scale)
                scaled[ObjectIdentifier(style)] = made
                string.addAttribute(.paragraphStyle, value: made, range: range)
            }
        }
    }

    /// How far the book's boxes are drawn above the chapter's first line and below its last
    /// (`PageFrame.blockShapes`): a box's padding where one holds that line, else 0.
    var boxReach: (start: CGFloat, end: CGFloat) {
        var reach: (start: CGFloat, end: CGFloat) = (0, 0)
        for block in blocks {
            guard case .box = block.kind else { continue }
            if block.range.lowerBound <= 0 { reach.start = style.boxPadding }
            if block.range.upperBound >= length { reach.end = style.boxPadding }
        }
        return reach
    }

    /// A hash, for this process, of the runs that move characters: headings, emphasis and
    /// strong, and with the book's formatting shown its bold, italic, sizes, scripts,
    /// alignment and blocks. A block's accent is in it too: blocks of one kind merge only when their
    /// accents match (`BookFormatting.blocks`), which decides where a box's padding goes.
    /// Colors and lines leave every character where it is.
    static func layoutRunsHash(_ runs: [ChapterContent.StyleRun], showsBookFormatting: Bool) -> Int {
        var hasher = Hasher()
        for run in runs {
            switch run.kind {
            case .heading, .emphasis, .strong:
                hasher.combine(run)
            case .bold, .italic, .textScale, .superscript, .subscript, .alignment, .noIndent, .block:
                if showsBookFormatting { hasher.combine(run) }
            case .color, .underline, .strikethrough:
                continue
            }
        }
        return hasher.finalize()
    }

    /// Whether a layout of `other` is this text's too (the same `LayoutKey`): the same
    /// characters, set alike, so every line and page of one is a line and page of the other,
    /// whatever their colors. The reader asks it of a chapter read again after the book's
    /// shown text changed (decision 121): a chapter no replacement touched keeps its lines on
    /// screen, and one that changed is laid out anew.
    public func laysOutLike(_ other: ChapterText) -> Bool {
        layoutKey == other.layoutKey
    }

    /// The size `picture` is shown at on a page, or in a column, of `spec` (`ImageRun`): a
    /// reader that decodes it no larger than this, at the screen's scale, keeps it sharp
    /// and holds no more of it than it shows.
    public func displaySize(of picture: ChapterPicture, in spec: PageSpec) -> CGSize {
        ImageRun.size(of: LayoutImage(picture), column: spec.textRect.size, style: style)
    }

    /// An image of the book decoded for the reader: at most `maxPixelSize` on its longer
    /// side (the screen's longer side in pixels, so no image is held larger than it can be
    /// shown), turned upright. Nil for data that is not an image.
    public static func decodeImage(_ data: Data, maxPixelSize: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixelSize, 1),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The size `decodeImage` gives this image, from the file's header alone: what a chapter
    /// is laid out with before, or without, its pictures being decoded. Nil for data that is
    /// not an image.
    public static func imagePixelSize(_ data: Data, maxPixelSize: CGFloat) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, width > 0, height > 0
        else { return nil }
        // EXIF orientations 5 to 8 turn the picture a quarter.
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let upright = (5...8).contains(orientation) ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let longer = max(upright.width, upright.height)
        let limit = max(maxPixelSize.rounded(.down), 1)
        guard longer > limit else { return upright }
        let scale = limit / longer
        return CGSize(width: max((upright.width * scale).rounded(), 1), height: max((upright.height * scale).rounded(), 1))
    }
}

/// A picture of a chapter: the book's resource it is read from and the size of its bitmap
/// as the reader decodes it (`ChapterText.imagePixelSize`), and the book's description of
/// it, which VoiceOver reads in its place (never the voice: PLAN 6).
public struct ChapterPicture: Sendable, Hashable {
    public let name: String
    public let pixelSize: CGSize
    public let altText: String?

    public init(name: String, pixelSize: CGSize, altText: String? = nil) {
        self.name = name
        self.pixelSize = pixelSize
        self.altText = altText
    }
}

/// An attachment whose U+FFFC is where the content says.
struct PlacedAttachment {
    let offset: Int
    /// Nil when the book has no readable image for it: it takes no room.
    let image: LayoutImage?
    /// The paragraph holds nothing else (whitespace aside): the image is set on a line of
    /// its own, centered, and a tall one gets a page of its own.
    let isAlone: Bool
}

/// A picture in the text, by name and size. A class, so a run delegate and a run's
/// attributes can hold it.
final class LayoutImage: Sendable {
    let picture: ChapterPicture

    init(_ picture: ChapterPicture) {
        self.picture = picture
    }

    /// The size the image is shown at when nothing limits it: one point per pixel, as a web
    /// view sizes an EPUB's images (CSS pixels).
    var naturalSize: CGSize {
        picture.pixelSize
    }
}
