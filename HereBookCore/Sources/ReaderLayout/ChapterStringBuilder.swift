import CoreGraphics
import CoreModel
import CoreText
import Foundation

/// Sets a chapter's display text in a `TextStyle`: body paragraphs with the appearance's
/// spacing, first-line indent and alignment; headings from the style runs, larger and bold,
/// neither indented nor justified, with a paragraph's space before them; emphasis and
/// strong on top of whatever size they are in; an image alone in its paragraph centered.
///
/// Paragraph styles always cover whole paragraphs, as CoreText requires.
struct ChapterStringBuilder {
    let string: NSAttributedString
    let attachments: [PlacedAttachment]
    let paragraphs: ParagraphIndex

    init(content: ChapterContent, style: TextStyle, pictureSizes: [String: CGSize]) {
        let text = NSMutableAttributedString(string: content.text, attributes: Self.bodyAttributes(style))
        let length = text.length
        let units = text.mutableString
        let paragraphs = ParagraphIndex(units: Array(content.text.utf16))
        self.paragraphs = paragraphs

        func wholeParagraphs(covering range: Range<Int>) -> NSRange {
            let lower = paragraphs.start(containing: range.lowerBound)
            let upper = paragraphs.end(containing: max(range.upperBound - 1, range.lowerBound))
            return NSRange(location: lower, length: upper - lower)
        }

        // Headings first, so emphasis inside a heading keeps the heading's size.
        let runs = content.styleRuns.compactMap { run in Self.clamped(run.range, to: length).map { (run.kind, $0) } }
        for case (.heading(let level), let range) in runs {
            text.addAttribute(.font, value: style.heading(level: level), range: NSRange(range))
            text.addAttribute(
                .paragraphStyle,
                value: PlatformParagraphStyle.reader(
                    lineSpacing: style.lineSpacing, paragraphSpacing: style.paragraphSpacing,
                    spacingBefore: style.paragraphSpacing),
                range: wholeParagraphs(covering: range))
        }
        for (kind, range) in runs {
            switch kind {
            case .heading: continue
            case .emphasis: Self.add(.traitItalic, to: text, in: NSRange(range))
            case .strong: Self.add(.traitBold, to: text, in: NSRange(range))
            // The book's own formatting (decision 70) is drawn by `BookFormatting`.
            case .color, .textScale, .underline, .strikethrough, .superscript, .subscript, .alignment, .noIndent,
                .block:
                continue
            }
        }

        var placed: [PlacedAttachment] = []
        for attachment in content.attachments.sorted(by: { $0.utf16Offset < $1.utf16Offset }) {
            let offset = attachment.utf16Offset
            guard offset >= 0, offset < length, units.character(at: offset) == 0xFFFC,
                placed.last?.offset != offset
            else { continue }
            let paragraph = wholeParagraphs(covering: offset..<(offset + 1))
            let isAlone = units.substring(with: paragraph).trimmingCharacters(in: .whitespacesAndNewlines) == "\u{FFFC}"
            let image = pictureSizes[attachment.resourceName].flatMap { size in
                size.width > 0 && size.height > 0
                    ? LayoutImage(ChapterPicture(name: attachment.resourceName, pixelSize: size)) : nil
            }
            placed.append(PlacedAttachment(offset: offset, image: image, isAlone: isAlone))
            if image != nil {
                guard isAlone else { continue }
                text.addAttribute(
                    .paragraphStyle,
                    value: PlatformParagraphStyle.reader(
                        lineSpacing: style.lineSpacing, paragraphSpacing: style.paragraphSpacing, alignment: .center),
                    range: paragraph)
            } else {
                // A skipped image takes no room: its placeholder is set tiny, and alone on
                // its line, the line gets no spacing either.
                text.addAttribute(
                    .font, value: TextStyle.font(.system, size: 1, language: nil),
                    range: NSRange(location: offset, length: 1))
                if isAlone { text.addAttribute(.paragraphStyle, value: PlatformParagraphStyle.reader(), range: paragraph) }
            }
        }
        attachments = placed
        string = NSAttributedString(attributedString: text)
    }

    static func bodyAttributes(_ style: TextStyle) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: style.body,
            .coreTextForegroundColor: style.textColor,
            .paragraphStyle: PlatformParagraphStyle.reader(
                lineSpacing: style.lineSpacing, paragraphSpacing: style.paragraphSpacing,
                firstLineIndent: style.firstLineIndent, alignment: style.justifies ? .justified : .natural),
        ]
        if let language = style.language { attributes[.coreTextLanguage] = language }
        return attributes
    }

    /// Emphasis and strong keep the size of the text they are in.
    private static func add(_ trait: CTFontSymbolicTraits, to text: NSMutableAttributedString, in range: NSRange) {
        text.enumerateAttribute(.font, in: range) { value, subrange, _ in
            guard let value else { return }
            // `.font` holds a CTFont (a `UIFont` is one).
            let font = value as! CTFont
            text.addAttribute(.font, value: TextStyle.adding(trait, to: font), range: subrange)
        }
    }

    private static func clamped(_ range: Range<Int>, to length: Int) -> Range<Int>? {
        let lower = max(range.lowerBound, 0)
        let upper = min(range.upperBound, length)
        return lower < upper ? lower..<upper : nil
    }
}
