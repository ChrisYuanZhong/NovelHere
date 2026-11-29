import BookLibrary
import CoreModel
import Foundation
import ImageIO
import UIKit

/// One chapter of the internal model (PLAN 4.1: display text, style runs, image
/// attachments) as the text the reader shows. The characters are the display text's,
/// unchanged, so every UTF-16 offset of a position, a highlight or a sentence points at the
/// same character on screen.
///
/// Runs off the main actor: a chapter can be over 100,000 characters, and its images are
/// read from the book and decoded here.
nonisolated enum ChapterRenderer {
    @concurrent
    static func render(
        _ content: ChapterContent, bookID: String, library: BookLibrary, style: ChapterStyle
    ) async -> sending NSAttributedString {
        let text = NSMutableAttributedString(
            string: content.text,
            attributes: [.font: style.body, .foregroundColor: UIColor.label, .paragraphStyle: paragraph(style)])
        let length = text.length
        for run in content.styleRuns {
            guard let range = clamped(run.range, to: length) else { continue }
            switch run.kind {
            case .heading(let level):
                text.addAttributes(
                    [.font: style.heading(level: level), .paragraphStyle: paragraph(style, spacingBefore: style.paragraphSpacing)],
                    range: range)
            case .emphasis:
                add(.traitItalic, to: text, in: range)
            case .strong:
                add(.traitBold, to: text, in: range)
            }
        }
        for attachment in content.attachments {
            // A newer chapter was asked for: what is built is thrown away.
            if Task.isCancelled { break }
            let offset = attachment.utf16Offset
            guard offset >= 0, offset < length, text.mutableString.character(at: offset) == 0xFFFC else { continue }
            let data = try? await library.resource(bookID: bookID, named: attachment.resourceName)
            let image = data.flatMap { decode($0, maxPixels: style.imageMaxPixels) }
            let range = NSRange(location: offset, length: 1)
            text.addAttribute(.attachment, value: FittedImageAttachment(image: image), range: range)
            if image != nil {
                text.addAttribute(.paragraphStyle, value: paragraph(style, alignment: .center), range: range)
            } else {
                collapse(range, in: text)
            }
        }
        return text
    }

    private static func paragraph(
        _ style: ChapterStyle, spacingBefore: CGFloat = 0, alignment: NSTextAlignment = .natural
    ) -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = style.lineSpacing
        paragraph.paragraphSpacing = style.paragraphSpacing
        paragraph.paragraphSpacingBefore = spacingBefore
        paragraph.alignment = alignment
        return paragraph
    }

    /// Emphasis and strong keep the size of the text they are in (a heading stays a heading).
    /// Fonts without an italic (most Chinese ones) stay upright.
    private static func add(_ trait: UIFontDescriptor.SymbolicTraits, to text: NSMutableAttributedString, in range: NSRange) {
        text.enumerateAttribute(.font, in: range) { value, subrange, _ in
            guard let font = value as? UIFont,
                let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(trait))
            else { return }
            text.addAttribute(.font, value: UIFont(descriptor: descriptor, size: font.pointSize), range: subrange)
        }
    }

    /// A skipped image takes no room: its placeholder is set tiny, and when it is alone on
    /// its line, the line gets no spacing either.
    private static func collapse(_ range: NSRange, in text: NSMutableAttributedString) {
        text.addAttribute(.font, value: UIFont.systemFont(ofSize: 1), range: range)
        let line = text.mutableString.paragraphRange(for: range)
        let rest = text.mutableString.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
        guard rest == "\u{FFFC}" else { return }
        text.addAttribute(.paragraphStyle, value: NSParagraphStyle(), range: line)
    }

    /// The image at the size it can be shown at most, at 1 pixel per point, the way a web
    /// view sizes an EPUB's images (CSS pixels); `FittedImageAttachment` scales it to the line.
    private static func decode(_ data: Data, maxPixels: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image, scale: 1, orientation: .up)
    }

    private static func clamped(_ range: Range<Int>, to length: Int) -> NSRange? {
        let lower = max(range.lowerBound, 0)
        let upper = min(range.upperBound, length)
        return lower < upper ? NSRange(location: lower, length: upper - lower) : nil
    }
}
