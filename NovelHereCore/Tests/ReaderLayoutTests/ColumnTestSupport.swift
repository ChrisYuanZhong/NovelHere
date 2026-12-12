import CoreGraphics
import CoreModel
import CoreText
import Foundation
import Testing
@testable import ReaderLayout

/// Chapters the column tests lay out: 故乡 (`Fixture.passages`) over and over, with
/// headings, pictures in a line, or tall pictures alone in their paragraphs among it.
enum ColumnFixture {
    enum Kind: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case plain, headings, inlinePictures, tallPictures

        var testDescription: String { rawValue }
    }

    static let inline = Fixture.image(width: 120, height: 80)
    static let tall = Fixture.image(width: 1200, height: 3000)

    /// About 36,000 UTF-16 units: the first report, then about eight stretches either way
    /// and a report between.
    static func text(_ kind: Kind, repeats: Int = 30) -> ChapterText {
        var paragraphs = ["故乡"]
        var runs: [ChapterContent.StyleRun] = [.init(range: 0..<2, kind: .heading(level: 1))]
        var attachments: [ChapterContent.Attachment] = []
        var offset = 3
        func add(_ paragraph: String) {
            paragraphs.append(paragraph)
            offset += paragraph.utf16.count + 1
        }
        for (index, passage) in Array(repeating: Fixture.passages, count: repeats).flatMap(\.self).enumerated() {
            if kind == .headings, index % 3 == 0 {
                // A heading every few paragraphs, h1 and h2 in turn, so stretches meet at
                // headings too.
                let heading = "第\(index / 3 + 1)节"
                let level = index % 2 == 0 ? 2 : 1
                runs.append(.init(range: offset..<(offset + heading.utf16.count), kind: .heading(level: level)))
                add(heading)
            }
            if kind == .tallPictures, index % 15 == 7 {
                attachments.append(.init(utf16Offset: offset, resourceName: "tall.png"))
                add("\u{FFFC}")
            }
            if kind == .inlinePictures, index % 7 == 3 {
                let middle = passage.index(passage.startIndex, offsetBy: passage.count / 2)
                let before = String(passage[..<middle])
                attachments.append(.init(utf16Offset: offset + before.utf16.count, resourceName: "inline.png"))
                add(before + "\u{FFFC}" + passage[middle...])
            } else {
                add(passage)
            }
        }
        let content = ChapterContent(
            title: "故乡", text: paragraphs.joined(separator: "\n"), styleRuns: runs, attachments: attachments)
        return Fixture.text(content, images: ["inline.png": inline, "tall.png": tall])
    }

    /// Every report of one layout around `anchor`, and its result.
    static func reports(_ text: ChapterText, _ spec: PageSpec = Fixture.phone, around anchor: Int)
        -> (reports: [ChapterColumn], result: ChapterColumn?)
    {
        let job = ColumnLayoutJob(text: text, spec: spec)
        var reports: [ChapterColumn] = []
        let result = job.run(anchor: anchor) { reports.append($0) }
        return (reports, result)
    }

    static func column(_ text: ChapterText, _ spec: PageSpec = Fixture.phone, around anchor: Int = 0) -> ChapterColumn {
        reports(text, spec, around: anchor).result!
    }

    /// The whole chapter as one frame of the page's text width and of any height: what a
    /// column must equal, up to a constant.
    static func wholeChapter(_ text: ChapterText, _ spec: PageSpec = Fixture.phone) -> [ColumnLine] {
        let height: CGFloat = 10_000_000
        let column = spec.textRect.size
        let framesetter = CTFramesetterCreateWithAttributedString(LayoutString(text: text, column: column).string)
        let frame = CTFramesetterCreateFrame(
            framesetter, CFRange(location: 0, length: text.length),
            CGPath(rect: CGRect(x: 0, y: 0, width: column.width, height: height), transform: nil), nil)
        precondition(CTFrameGetVisibleStringRange(frame).length == text.length, "the reference frame is too short")
        let lines = CTFrameGetLines(frame) as? [CTLine] ?? []
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        return zip(lines, origins).map { line, origin in
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            let range = CTLineGetStringRange(line)
            let baseline = height - origin.y
            return ColumnLine(
                range: range.location..<(range.location + range.length), top: baseline - ascent,
                bottom: baseline + descent, baseline: baseline)
        }
    }
}
