import CoreModel
import Foundation

/// A rectangle in a page's display space: points from the bottom left corner of the page
/// as it is shown (crop box, rotation applied), y up. Doubles rather than `CGRect`, so the
/// reflow rules are plain values a test can write down.
struct PDFBox: Sendable, Hashable, Codable {
    var minX: Double
    var minY: Double
    var maxX: Double
    var maxY: Double

    var width: Double { maxX - minX }
    var height: Double { maxY - minY }
    var midY: Double { (minY + maxY) / 2 }

    init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX
        self.minY = minY
        self.maxX = max(minX, maxX)
        self.maxY = max(minY, maxY)
    }

    init(x: Double, y: Double, width: Double, height: Double) {
        self.init(minX: x, minY: y, maxX: x + max(0, width), maxY: y + max(0, height))
    }
}

/// How a stretch of a line is set, as the PDF sets it.
struct PDFTextStyle: Sendable, Hashable, Codable {
    enum Shift: Sendable, Hashable, Codable {
        case none, superscript, `subscript`
    }

    /// Effective size in points: the font size with the text and graphics scale applied.
    var size: Double
    var isBold: Bool
    var isItalic: Bool
    /// Fill color, opaque sRGB; nil when it could not be read.
    var color: ReaderColor?
    /// Raised or lowered against the rest of its line (footnote markers, formulas).
    var shift: Shift

    init(size: Double, isBold: Bool = false, isItalic: Bool = false, color: ReaderColor? = nil, shift: Shift = .none) {
        self.size = size
        self.isBold = isBold
        self.isItalic = isItalic
        self.color = color
        self.shift = shift
    }
}

/// A stretch of a line in one style.
struct PDFTextSpan: Sendable, Hashable, Codable {
    /// UTF-16 offsets into the line's text.
    var range: Range<Int>
    var style: PDFTextStyle
}

/// One line of a page as PDFKit groups the page's text.
struct PDFTextLine: Sendable, Hashable, Codable {
    /// The line's characters, trimmed, with ligatures spelled out and no line breaks.
    var text: String
    var box: PDFBox
    /// Cover `text` in order; may leave gaps (spaces PDFKit inserted have no style).
    var spans: [PDFTextSpan]
    /// The size most of the line's characters have.
    var size: Double
    /// The line starts with a drop cap (a large initial set down into the lines below), and
    /// this is the cap's box: `box` is that of the rest of the line from the cap's left
    /// edge, so the line is no indented paragraph start, and neither are the lines beside
    /// the cap.
    var dropCap: PDFBox?
    var recognitionConfidence: Float?
    var tableRow: Bool?

    init(text: String, box: PDFBox, spans: [PDFTextSpan], size: Double? = nil, dropCap: PDFBox? = nil) {
        self.text = text
        self.box = box
        self.spans = spans
        self.size = size ?? Self.dominantSize(of: spans)
        self.dropCap = dropCap
    }

    /// The size of most characters (by UTF-16 count), 0 without spans.
    static func dominantSize(of spans: [PDFTextSpan]) -> Double {
        var weights: [Double: Int] = [:]
        for span in spans { weights[span.style.size, default: 0] += span.range.count }
        return weights.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key ?? 0
    }
}

/// The text of one page, its lines in PDFKit's reading order.
struct PDFPageText: Sendable, Hashable, Codable {
    var index: Int
    var width: Double
    var height: Double
    var lines: [PDFTextLine]
    var recognized = false
}
