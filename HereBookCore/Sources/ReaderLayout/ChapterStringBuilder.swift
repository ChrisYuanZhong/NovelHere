import CoreGraphics
import CoreModel
import CoreText
import Foundation

/// Sets a chapter's display text in a `TextStyle`: body paragraphs with the appearance's
/// spacing, first-line indent and alignment; headings from the style runs, larger and bold,
/// neither indented nor justified, with a paragraph's space before them; emphasis and
/// strong on top of whatever size they are in; an image alone in its paragraph centered.
///
/// While the appearance shows the book's formatting, its bold and italic are set as strong
/// and emphasis are, and its colors, sizes, lines, scripts, alignment and set-off blocks on
/// top (`BookFormatting`); with it off, the string is exactly what it was before the book's
/// formatting was kept.
///
/// Paragraph styles always cover whole paragraphs, as CoreText requires.
struct ChapterStringBuilder {
    let string: NSAttributedString
    let attachments: [PlacedAttachment]
    let paragraphs: ParagraphIndex
    /// The book's set-off blocks, in text order; none while its formatting is not shown.
    let blocks: [BlockDecoration]
    /// The paragraphs the blocks inset, sorted and joined, and the most of a column one of
    /// them takes beside its text (`BookFormatting.SetBlocks`).
    let insetParagraphs: [Range<Int>]
    let blockReach: CGFloat
    /// Where the book's strikethroughs are, sorted and joined; none while its formatting is
    /// not shown.
    let strikethroughs: [Range<Int>]
    /// Where the book's colors other than grays are (`readerBookColor`), sorted and joined;
    /// none while its formatting is not shown.
    let bookColors: [Range<Int>]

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

        // Headings first, so emphasis inside a heading keeps the heading's size. The book's own
        // bold and italic go with strong and emphasis, before its sizes, which keep the face.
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
            case .italic where style.showsBookFormatting: Self.add(.traitItalic, to: text, in: NSRange(range))
            case .bold where style.showsBookFormatting: Self.add(.traitBold, to: text, in: NSRange(range))
            case .italic, .bold: continue
            // The book's own formatting (decision 70) is set by `BookFormatting`.
            case .color, .textScale, .underline, .strikethrough, .superscript, .subscript, .alignment, .noIndent,
                .block:
                continue
            }
        }
        let formatted = style.showsBookFormatting ? runs.map { (kind: $0.0, range: $0.1) } : []
        let blocks = BookFormatting.blocks(formatted, paragraphs: paragraphs, style: style)
        strikethroughs = BookFormatting.joined(formatted.compactMap { $0.kind == .strikethrough ? $0.range : nil })
        if !formatted.isEmpty {
            var headings: [Range<Int>] = []
            for case (.heading, let range) in runs { headings.append(range) }
            BookFormatting.setCharacterKinds(
                formatted, in: text, style: style, headings: BookFormatting.joined(headings),
                boxLayers: BookFormatting.layers(of: blocks.filter { $0.kind == .box }.map(\.range)))
        }

        var placed: [PlacedAttachment] = []
        var pictureParagraphs: Set<Int> = []
        for attachment in content.attachments.sorted(by: { $0.utf16Offset < $1.utf16Offset }) {
            let offset = attachment.utf16Offset
            guard offset >= 0, offset < length, units.character(at: offset) == 0xFFFC,
                placed.last?.offset != offset
            else { continue }
            let paragraph = wholeParagraphs(covering: offset..<(offset + 1))
            let isAlone = units.substring(with: paragraph).trimmingCharacters(in: .whitespacesAndNewlines) == "\u{FFFC}"
            let image = pictureSizes[attachment.resourceName].flatMap { size in
                size.width > 0 && size.height > 0
                    ? LayoutImage(
                        ChapterPicture(name: attachment.resourceName, pixelSize: size, altText: attachment.altText)) : nil
            }
            placed.append(PlacedAttachment(offset: offset, image: image, isAlone: isAlone))
            if image != nil {
                guard isAlone else { continue }
                pictureParagraphs.insert(paragraph.location)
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
        let set = formatted.isEmpty
            ? nil
            : BookFormatting.setParagraphKinds(
                formatted, blocks: blocks, in: text, style: style, paragraphs: paragraphs,
                pictureParagraphs: pictureParagraphs)
        self.blocks = set?.decorations ?? []
        insetParagraphs = set?.insetParagraphs ?? []
        blockReach = set?.reach ?? 0
        var colored: [Range<Int>] = []
        if !formatted.isEmpty {
            text.enumerateAttribute(.readerBookColor, in: NSRange(location: 0, length: length)) { value, range, _ in
                if value != nil, let range = Range(range) { colored.append(range) }
            }
        }
        bookColors = BookFormatting.joined(colored)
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

    /// Emphasis and strong, and the book's italic and bold, keep the size of the text they are
    /// in.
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
