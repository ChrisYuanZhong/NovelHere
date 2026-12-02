import CoreGraphics
import CoreModel
import CoreText
import Foundation
@testable import ReaderLayout

/// Chapters with the book's own formatting (decision 70) for the formatting tests: 故乡's
/// paragraphs (`Fixture.passages`) with each kind of run on its own paragraph or part of
/// one, so a test finds a kind's text by name.
struct FormattedChapter {
    typealias Kind = ChapterContent.StyleRun.Kind

    private(set) var paragraphs: [String] = []
    private(set) var runs: [ChapterContent.StyleRun] = []
    /// Where each named piece is: a paragraph (its "\n" left out) or a part of one.
    private(set) var places: [String: Range<Int>] = [:]
    private var length = 0

    /// Adds a paragraph; `kinds` cover all of it (its "\n" too, as paragraph kinds are
    /// stored).
    mutating func paragraph(_ text: String, name: String? = nil, _ kinds: Kind...) {
        let start = length + (paragraphs.isEmpty ? 0 : 1)
        let range = start..<(start + text.utf16.count)
        paragraphs.append(text)
        length = range.upperBound
        if let name { places[name] = range }
        for kind in kinds {
            let covered = kind.isParagraphKind ? start..<(range.upperBound + 1) : range
            runs.append(ChapterContent.StyleRun(range: covered, kind: kind))
        }
    }

    /// Adds a paragraph of `before`, `marked` and `after`, `kinds` covering `marked` alone.
    mutating func paragraph(_ before: String, marked: String, name: String, _ kinds: Kind..., after: String) {
        paragraph(before, marked: marked, name: name, kinds, after: after)
    }

    mutating func paragraph(_ before: String, marked: String, name: String, _ kinds: [Kind], after: String) {
        let start = length + (paragraphs.isEmpty ? 0 : 1)
        let lower = start + before.utf16.count
        paragraph(before + marked + after)
        places[name] = lower..<(lower + marked.utf16.count)
        for kind in kinds { runs.append(ChapterContent.StyleRun(range: lower..<(lower + marked.utf16.count), kind: kind)) }
    }

    /// Marks `kind` over the paragraphs named `first` through `last`, as one run.
    mutating func block(_ kind: Kind, from first: String, to last: String) {
        guard let lower = places[first]?.lowerBound, let upper = places[last]?.upperBound else { return }
        runs.append(ChapterContent.StyleRun(range: lower..<(upper + 1), kind: kind))
    }

    var content: ChapterContent {
        let text = paragraphs.joined(separator: "\n")
        return ChapterContent(title: "故乡", text: text, styleRuns: ChapterContent.StyleRun.stored(runs, in: text))
    }

    /// The same chapter with only its headings, emphasis and strong: what the reader set
    /// before the book's formatting was kept.
    var structureOnly: ChapterContent {
        var content = content
        content.styleRuns = content.styleRuns.filter { run in
            switch run.kind {
            case .heading, .emphasis, .strong: true
            default: false
            }
        }
        return content
    }

    func range(_ name: String) -> Range<Int> {
        places[name]!
    }

    /// One of everything, among enough of 故乡 to fill a few pages.
    static var everything: FormattedChapter {
        let passages = Fixture.passages
        var chapter = FormattedChapter()
        chapter.paragraph("故乡", name: "heading", .heading(level: 1), .alignment(.center), .color(ReaderColor(hex: 0xB50A02)))
        chapter.paragraph(passages[0], name: "body")
        chapter.paragraph("红色的字：", marked: "严寒", name: "red", .color(ReaderColor(hex: 0xFF0000)), after: passages[1])
        chapter.paragraph("灰色的字：", marked: "故乡", name: "gray", .color(ReaderColor(hex: 0x333333)), after: "。")
        chapter.paragraph("大的字：", marked: "深冬", name: "large", .textScale(1.2), after: passages[2])
        chapter.paragraph("更大的字：", marked: "荒村", name: "huge", .textScale(3), after: "。")
        chapter.paragraph("几乎一样：", marked: "悲凉", name: "almost", .textScale(0.97), after: "。")
        chapter.paragraph("粗而大：", marked: "影像", name: "strongLarge", .strong, .textScale(1.3), after: "。")
        chapter.paragraph("书里的粗体：", marked: "加重的字", name: "bold", .bold, after: "，照样读。")
        chapter.paragraph("书里的斜体：", marked: "倾斜的字", name: "italic", .italic, after: "，照样读。")
        chapter.paragraph("又粗又大：", marked: "放大的字", name: "boldLarge", .bold, .textScale(1.3), after: "。")
        chapter.paragraph("下划线：", marked: "言辞", name: "underline", .underline, after: "。")
        chapter.paragraph("删除线：", marked: "仿佛也就如此", name: "struck", .strikethrough, after: "。")
        chapter.paragraph("H", marked: "2", name: "subscript", .subscript, after: "O and x² = x")
        chapter.paragraph("Note", marked: "1", name: "superscript", .superscript, after: " follows the word.")
        chapter.paragraph(passages[3], name: "center", .alignment(.center))
        chapter.paragraph(passages[4], name: "trailing", .alignment(.trailing))
        chapter.paragraph(passages[5], name: "leading", .alignment(.leading))
        chapter.paragraph(passages[6], name: "flush", .noIndent)
        chapter.paragraph(passages[7], name: "quote1")
        chapter.paragraph(passages[8], name: "quote2")
        chapter.block(.block(.quote, accent: nil), from: "quote1", to: "quote2")
        chapter.paragraph(passages[9], name: "box1")
        chapter.paragraph(
            "盒子里的", marked: "红字", name: "boxRed", .color(ReaderColor(hex: 0xC0392B)), after: passages[10])
        chapter.block(.block(.box, accent: ReaderColor(hex: 0x008080)), from: "box1", to: "boxRed")
        for (index, passage) in passages.dropFirst(11).enumerated() {
            chapter.paragraph(passage, name: "after\(index)")
        }
        return chapter
    }
}

extension Fixture {
    /// A chapter set with the book's formatting shown (or not), on a theme.
    static func formatted(
        _ content: ChapterContent, shows: Bool = true, theme: ReaderTheme = .paper, increasedContrast: Bool = false,
        boldText: Bool = false, size: Double = 19
    ) -> ChapterText {
        ChapterText(
            content: content, appearance: ReaderAppearance(fontSize: size, showsBookFormatting: shows),
            palette: theme.palette, boldText: boldText, increasedContrast: increasedContrast)
    }
}

extension ChapterText {
    func font(at offset: Int) -> CTFont {
        string.attribute(.font, at: offset, effectiveRange: nil) as! CTFont
    }

    func color(at offset: Int) -> CGColor {
        string.attribute(.coreTextForegroundColor, at: offset, effectiveRange: nil) as! CGColor
    }

    func paragraphStyle(at offset: Int) -> PlatformParagraphStyle {
        string.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as! PlatformParagraphStyle
    }
}
