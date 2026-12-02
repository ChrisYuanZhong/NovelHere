import CoreGraphics
import Foundation

/// A chapter set for one text column: its string with the space of every image
/// (`ImageRun`) and the book's blocks inset as far as the column allows
/// (`ChapterText.blockScale(columnWidth:)`), and the chapter divided into segments that no
/// page crosses. A tall image
/// alone in its paragraph (`ImageRun.hasOwnPage`) is a segment, and a page, of its own: the
/// text before it ends a page there, the text after it starts a new one.
struct LayoutString {
    struct Segment {
        /// Whole paragraphs, "\n" included.
        let range: Range<Int>
        let isImage: Bool
    }

    let string: NSAttributedString
    /// In text order, together covering the chapter. Never empty.
    let segments: [Segment]

    init(text: ChapterText, column: CGSize) {
        let scale = text.blockScale(columnWidth: column.width)
        if text.attachments.isEmpty, scale >= 1 {
            string = text.string
        } else {
            let string = NSMutableAttributedString(attributedString: text.string)
            text.scaleBlockInsets(in: string, from: 0, scale: scale)
            ImageRun.addRuns(for: text.attachments, in: 0..<text.length, to: string, column: column, style: text.style)
            self.string = string
        }
        var segments: [Segment] = []
        var start = 0
        for attachment in text.attachments where ImageRun.hasOwnPage(attachment, column: column, style: text.style) {
            let paragraph = text.paragraphs.start(containing: attachment.offset)
            let end = text.paragraphs.end(containing: attachment.offset)
            if paragraph > start { segments.append(Segment(range: start..<paragraph, isImage: false)) }
            segments.append(Segment(range: paragraph..<end, isImage: true))
            start = end
        }
        if start < text.length || segments.isEmpty {
            segments.append(Segment(range: start..<text.length, isImage: false))
        }
        self.segments = segments
    }

    /// The index of the segment that holds `offset` (the last one for the chapter's end).
    func segmentIndex(containing offset: Int) -> Int {
        segments.firstIndex { $0.range.contains(offset) } ?? segments.count - 1
    }
}
