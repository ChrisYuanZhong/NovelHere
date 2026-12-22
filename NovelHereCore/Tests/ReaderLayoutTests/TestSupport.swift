import CoreGraphics
import CoreModel
import CoreText
import Foundation
@testable import ReaderLayout

/// Chapters, pages and pictures the layout tests use. The text is Lu Xun's 故乡 (1921, in
/// the public domain): Fixtures/guxiang.txt, one paragraph per line.
enum Fixture {
    static let passages: [String] = {
        let url = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!.appendingPathComponent("guxiang.txt")
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }()

    /// An iPhone-sized page (402 x 874 pt) with room for the Dynamic Island, the home
    /// indicator and the default side margins.
    static let phone = PageSpec(
        size: CGSize(width: 402, height: 874), insets: PageInsets(top: 68, left: 20, bottom: 50, right: 20))
    /// The same phone turned sideways.
    static let phoneLandscape = PageSpec(
        size: CGSize(width: 874, height: 402), insets: PageInsets(top: 24, left: 80, bottom: 30, right: 80))

    static let palette = ReaderTheme.paper.palette

    /// A heading paragraph, then the passages `repeats` times over.
    static func chapter(title: String = "故乡", repeats: Int = 1) -> ChapterContent {
        let paragraphs = [title] + Array(repeating: passages, count: repeats).flatMap(\.self)
        return ChapterContent(
            title: title, text: paragraphs.joined(separator: "\n"),
            styleRuns: [.init(range: 0..<title.utf16.count, kind: .heading(level: 1))])
    }

    /// A chapter set with `images` as its pictures (their sizes; drawing is handed the
    /// bitmaps, `DrawnPage`).
    static func text(
        _ content: ChapterContent = chapter(), size: Double = 19, appearance: ReaderAppearance? = nil,
        fontScale: Double = 1, images: [String: CGImage] = [:], language: String? = nil, boldText: Bool = false
    ) -> ChapterText {
        ChapterText(
            content: content, appearance: appearance ?? ReaderAppearance(fontSize: size), palette: palette,
            fontScale: fontScale, language: language,
            pictureSizes: images.mapValues { CGSize(width: $0.width, height: $0.height) }, boldText: boldText)
    }

    /// A picture whose top half is `top` and bottom half `bottom` (sRGB components), to see
    /// that it is drawn upright.
    static func image(width: Int, height: Int, top: (CGFloat, CGFloat, CGFloat) = (1, 0, 0),
                      bottom: (CGFloat, CGFloat, CGFloat) = (0, 1, 0)) -> CGImage {
        let context = bitmap(width: width, height: height)
        // Bitmap contexts have y upward: the top half is the upper y range.
        context.setFillColor(CGColor(srgbRed: bottom.0, green: bottom.1, blue: bottom.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
        context.setFillColor(CGColor(srgbRed: top.0, green: top.1, blue: top.2, alpha: 1))
        context.fill(CGRect(x: 0, y: height / 2, width: width, height: height - height / 2))
        return context.makeImage()!
    }

    static func bitmap(width: Int, height: Int) -> CGContext {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }
}

/// A page drawn the way a `UIView` draws it (origin at the top left, y downward), read
/// back pixel by pixel.
struct DrawnPage {
    let context: CGContext
    let width: Int
    let height: Int

    init(
        _ frame: PageFrame, backdrop: PageBackdrop? = nil, highlights: [PageHighlight] = [],
        pictures: [String: CGImage] = [:]
    ) {
        width = Int(frame.pageSize.width)
        height = Int(frame.pageSize.height)
        context = Fixture.bitmap(width: width, height: height)
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        frame.draw(in: context, backdrop: backdrop, highlights: highlights, pictures: pictures)
    }

    /// A page's own bitmap (`PageFrame.image`), read back by pixel.
    init(_ image: CGImage) {
        width = image.width
        height = image.height
        context = Fixture.bitmap(width: width, height: height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }

    /// The pixel at page point (x, y), as 0...255 red, green, blue.
    func pixel(x: Int, y: Int) -> (red: Int, green: Int, blue: Int) {
        let data = context.data!.assumingMemoryBound(to: UInt8.self)
        // The bitmap's first row is the page's top.
        let index = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
        return (Int(data[index]), Int(data[index + 1]), Int(data[index + 2]))
    }

    func pixel(at point: CGPoint) -> (red: Int, green: Int, blue: Int) {
        pixel(x: Int(point.x), y: Int(point.y))
    }
}

extension PageLayoutEngine {
    /// Every snapshot of one pagination, the last complete.
    func snapshots(of text: ChapterText, in spec: PageSpec, around anchor: Int) async -> [Pagination] {
        var result: [Pagination] = []
        for await pagination in layout(text, in: spec, around: anchor) { result.append(pagination) }
        return result
    }

    func pagination(of text: ChapterText, in spec: PageSpec, around anchor: Int = 0) async -> Pagination {
        await snapshots(of: text, in: spec, around: anchor).last!
    }
}

/// The UTF-16 units of a string, for looking at single characters.
func units(_ text: ChapterText) -> [UInt16] {
    Array(text.text.utf16)
}

/// A frame of the whole chapter's layout string for a page, laid out the way the paginator
/// lays it out, for comparing with `PageFrame`.
func chapterFrame(_ text: ChapterText, page: Page, spec: PageSpec) -> CTFrame {
    let layout = LayoutString(text: text, column: spec.textRect.size)
    let framesetter = CTFramesetterCreateWithAttributedString(layout.string)
    return CTFramesetterCreateFrame(
        framesetter, CFRange(location: page.range.lowerBound, length: page.range.count),
        CGPath(rect: CGRect(origin: .zero, size: spec.textRect.size), transform: nil), nil)
}
