import CoreGraphics
import CoreModel
import CoreText
import Foundation
import PDFKit
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Reads one page's lines from PDFKit: the text and styles from the page's attributed
/// string, the geometry from its selection by line.
///
/// Measured on a 500-page generated book (Mac, 2026-12-01): the attributed string costs
/// about 6 ms a page and the selection by line with its bounds and ranges about 0.2 ms
/// more; the plain string alone is 1.6 ms but has no fonts or colors. The attributed string
/// does not get faster on several threads (PDFKit serializes it). Per-character bounds
/// (`characterBounds(at:)`) do not line up with the string's line breaks, so lines come
/// from the selection, which also hands each line's character range directly.
enum PDFPageReader {
    /// A page with more text than this (a malicious or broken file) keeps only the start.
    static let maxCharactersPerPage = 100_000
    static let maxLinesPerPage = 5_000
    /// A drop cap is one letter at least this many times the size of the rest of its line.
    static let dropCapRatio = 2.0

    static func read(_ page: PDFPage, index: Int) -> PDFPageText {
        let transform = page.transform(for: .cropBox)
        let shown = page.bounds(for: .cropBox).applying(transform).standardized
        guard shown.isFiniteRect, shown.width > 0, shown.height > 0 else {
            return PDFPageText(index: index, width: 0, height: 0, lines: [])
        }
        var result = PDFPageText(index: index, width: Double(shown.width), height: Double(shown.height), lines: [])
        guard let attributed = page.attributedString else { return result }
        let length = min(attributed.length, maxCharactersPerPage)
        guard length > 0, let all = page.selection(for: NSRange(location: 0, length: length)) else { return result }
        let string = attributed.string as NSString

        func displayBox(_ rect: CGRect) -> PDFBox? {
            let shownRect = rect.applying(transform).standardized
            guard shownRect.isFiniteRect else { return nil }
            return PDFBox(
                x: Double(shownRect.minX - shown.minX), y: Double(shownRect.minY - shown.minY),
                width: Double(shownRect.width), height: Double(shownRect.height))
        }

        var colors = ColorReader()
        var consumed = 0
        for selection in all.selectionsByLine() {
            guard result.lines.count < maxLinesPerPage else { break }
            let count = selection.numberOfTextRanges(on: page)
            guard count > 0 else { continue }
            let first = selection.range(at: 0, on: page)
            let last = selection.range(at: count - 1, on: page)
            guard first.location >= 0, first.location < length, last.location >= 0, last.location < length,
                  last.length >= 0, last.length <= length
            else { continue }
            // Lines never share characters: a line that reaches back into the one before
            // starts where that one ended.
            let lower = max(first.location, consumed)
            let upper = min(last.location + last.length, length)
            guard lower < upper, let box = displayBox(selection.bounds(for: page)) else { continue }
            consumed = upper

            var built = LineBuilder()
            attributed.enumerateAttributes(in: NSRange(location: lower, length: upper - lower), options: []) { attributes, range, _ in
                built.append(string.substring(with: range), pageRange: range, style: style(of: attributes, colors: &colors))
            }
            guard let (finished, spanRanges) = built.finish(box: box) else { continue }
            var line = finished
            markDropCap(of: &line, spanRanges: spanRanges, page: page, displayBox: displayBox)
            result.lines.append(line)
        }
        DropCaps.attach(in: &result.lines)
        return result
    }

    // MARK: Styles

    static func style(of attributes: [NSAttributedString.Key: Any], colors: inout ColorReader) -> PDFTextStyle? {
        guard let font = ctFont(attributes[.font]) else { return nil }
        let size = Double(CTFontGetSize(font))
        guard size.isFinite, size > 0, size < 5_000 else { return nil }
        let traits = CTFontGetSymbolicTraits(font)
        let named = FontNameStyle(postScriptName: CTFontCopyPostScriptName(font) as String)
        let color = colors.color(of: attributes[fillColorKey]) ?? colors.color(of: attributes[.foregroundColor])
        let offset = (attributes[baselineOffsetKey] as? NSNumber)?.doubleValue ?? 0
        return PDFTextStyle(
            size: (size * 100).rounded() / 100,
            isBold: traits.contains(.traitBold) || named.isBold,
            isItalic: traits.contains(.traitItalic) || named.isItalic,
            color: color,
            shift: TextShift.classify(baselineOffset: offset, size: size))
    }

    /// How far PDFKit finds a run's baseline above (positive) or below its line's.
    static let baselineOffsetKey = NSAttributedString.Key(kCTBaselineOffsetAttributeName as String)

    /// The fill color PDFKit puts on its attributed string as a `CGColor` (as well as the
    /// platform color under `.foregroundColor`).
    static let fillColorKey = NSAttributedString.Key("kCPfillColor")

    private static func ctFont(_ value: Any?) -> CTFont? {
        guard let value else { return nil }
        let object = value as AnyObject
        guard CFGetTypeID(object) == CTFontGetTypeID() else { return nil }
        // Checked just above: NSFont and UIFont are toll-free bridged to CTFont.
        return (object as! CTFont)
    }

    /// A line that opens with a drop cap gets the box of the rest of the line (from the
    /// left edge of the cap), and keeps the cap's box.
    private static func markDropCap(
        of line: inout PDFTextLine, spanRanges: [NSRange], page: PDFPage, displayBox: (CGRect) -> PDFBox?
    ) {
        guard line.spans.count >= 2, spanRanges.count == line.spans.count,
              let cap = line.spans.first, cap.range == 0..<1,
              line.text.unicodeScalars.first?.properties.isAlphabetic == true
        else { return }
        let restSize = PDFTextLine.dominantSize(of: Array(line.spans.dropFirst()))
        guard restSize > 0, cap.style.size >= restSize * dropCapRatio,
              let restStart = spanRanges.dropFirst().first?.location, let restEnd = spanRanges.last.map(NSMaxRange),
              restEnd > restStart,
              let selection = page.selection(for: NSRange(location: restStart, length: restEnd - restStart)),
              let restBox = displayBox(selection.bounds(for: page))
        else { return }
        line.dropCap = PDFBox(minX: line.box.minX, minY: line.box.minY, maxX: max(line.box.minX, restBox.minX), maxY: line.box.maxY)
        line.box = PDFBox(minX: line.box.minX, minY: restBox.minY, maxX: max(line.box.maxX, restBox.maxX), maxY: restBox.maxY)
        line.size = restSize
    }
}

/// Raised or lowered text, from the baseline offset PDFKit reports for a run.
enum TextShift {
    static func classify(baselineOffset: Double, size: Double) -> PDFTextStyle.Shift {
        guard baselineOffset.isFinite, size > 0 else { return .none }
        // A fifth of the run's own size or more (superscripts are raised a third or more of
        // the body's size, subscripts lowered a fifth); less is jitter in how text was placed.
        if baselineOffset >= size * 0.2 { return .superscript }
        if baselineOffset <= -size * 0.2 { return .subscript }
        return .none
    }
}

/// A drop cap PDFKit reads into the line beside its baseline (the second of the lines it
/// spans) belongs at the start of the paragraph: it moves to the first line beside it.
enum DropCaps {
    static func attach(in lines: inout [PDFTextLine]) {
        for index in lines.indices.dropFirst() {
            guard let cap = lines[index].dropCap, lines[index].spans.first?.range == 0..<1,
                  lines[index].text.utf16.count > 1, lines[index - 1].dropCap == nil
            else { continue }
            let previous = lines[index - 1]
            let slack = 2.0
            guard previous.box.minY >= cap.minY - slack, previous.box.maxY <= cap.maxY + slack,
                  previous.box.minX >= cap.maxX - slack, let capSpan = lines[index].spans.first
            else { continue }
            let capText = String(decoding: Array(lines[index].text.utf16.prefix(1)), as: UTF16.self)
            var first = previous
            first.text = capText + previous.text
            first.spans = [PDFTextSpan(range: 0..<1, style: capSpan.style)] + previous.spans.map {
                PDFTextSpan(range: $0.range.lowerBound + 1..<$0.range.upperBound + 1, style: $0.style)
            }
            first.box = PDFBox(minX: cap.minX, minY: previous.box.minY, maxX: previous.box.maxX, maxY: previous.box.maxY)
            first.dropCap = cap
            var second = lines[index]
            second.text = String(decoding: Array(second.text.utf16.dropFirst()), as: UTF16.self)
            second.spans = second.spans.dropFirst().map {
                PDFTextSpan(range: $0.range.lowerBound - 1..<$0.range.upperBound - 1, style: $0.style)
            }
            second.box = PDFBox(minX: cap.maxX, minY: second.box.minY, maxX: second.box.maxX, maxY: second.box.maxY)
            second.dropCap = nil
            lines[index - 1] = first
            lines[index] = second
        }
    }
}

/// Bold and italic as a font's PostScript name spells them ("MinionPro-BoldIt",
/// "ABCDEF+TimesNewRomanPS-ItalicMT"), for embedded fonts whose traits say nothing.
struct FontNameStyle: Sendable, Equatable {
    var isBold: Bool
    var isItalic: Bool

    init(postScriptName: String) {
        // The style is what follows the family, after the last "-" or ",".
        let parts = postScriptName.lowercased().split(whereSeparator: { $0 == "-" || $0 == "," })
        let style = parts.count > 1 ? String(parts[parts.count - 1]) : ""
        isBold = ["bold", "black", "heavy"].contains { style.contains($0) }
        isItalic = style.contains("italic") || style.contains("oblique") || style.hasSuffix("it")
            || style.hasSuffix("itmt")
    }
}

/// Converts PDFKit's colors to opaque sRGB, remembering each color it has seen.
struct ColorReader {
    private var cache: [CGColor: ReaderColor?] = [:]
    private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)

    mutating func color(of value: Any?) -> ReaderColor? {
        guard let cgColor = Self.cgColor(value) else { return nil }
        if let known = cache[cgColor] { return known }
        var color: ReaderColor?
        if let sRGB, let converted = cgColor.converted(to: sRGB, intent: .relativeColorimetric, options: nil),
           let components = converted.components, components.count >= 3,
           components.prefix(3).allSatisfy(\.isFinite) {
            color = ReaderColor(red: Double(components[0]), green: Double(components[1]), blue: Double(components[2]))
        }
        if cache.count < 1_024 { cache[cgColor] = color }
        return color
    }

    private static func cgColor(_ value: Any?) -> CGColor? {
        guard let value else { return nil }
        let object = value as AnyObject
        if CFGetTypeID(object) == CGColor.typeID {
            // Checked just above.
            return (object as! CGColor)
        }
        #if canImport(AppKit)
        return (object as? NSColor)?.cgColor
        #elseif canImport(UIKit)
        return (object as? UIColor)?.cgColor
        #else
        return nil
        #endif
    }
}

/// Builds one line's text and spans from the attributed string's runs.
struct LineBuilder {
    private var scalars = String.UnicodeScalarView()
    private var length = 0
    private var spans: [PDFTextSpan] = []
    /// Per span, the range of the page's string it came from.
    private var pageRanges: [NSRange] = []

    mutating func append(_ piece: String, pageRange: NSRange, style: PDFTextStyle?) {
        let start = length
        for scalar in piece.unicodeScalars {
            append(scalar)
        }
        guard length > start, let style else { return }
        spans.append(PDFTextSpan(range: start..<length, style: style))
        pageRanges.append(pageRange)
    }

    private mutating func append(_ scalar: Unicode.Scalar) {
        switch scalar.value {
        case 0x0A, 0x0D, 0x09, 0x0B, 0x0C, 0x85, 0x2028, 0x2029:
            add(" ")
        case 0x00...0x1F, 0x7F...0x9F, 0x200B, 0xFEFF, 0xFFFC, 0xE000...0xF8FF:
            // Controls, the attachment placeholder, and private-use code points (glyphs of
            // fonts with no Unicode mapping): nothing a reader could use.
            break
        case 0xFB00: add("f"); add("f")
        case 0xFB01: add("f"); add("i")
        case 0xFB02: add("f"); add("l")
        case 0xFB03: add("f"); add("f"); add("i")
        case 0xFB04: add("f"); add("f"); add("l")
        case 0xFB05, 0xFB06: add("s"); add("t")
        default:
            add(scalar)
        }
    }

    private mutating func add(_ scalar: Unicode.Scalar) {
        scalars.append(scalar)
        length += scalar.value > 0xFFFF ? 2 : 1
    }

    /// The line, trimmed, and per span the range of the page's string it came from; nil
    /// when nothing but whitespace is left.
    func finish(box: PDFBox) -> (PDFTextLine, [NSRange])? {
        let text = String(scalars)
        let units = Array(text.utf16)
        var lower = 0
        var upper = units.count
        while lower < upper, Self.isSpace(units[lower]) { lower += 1 }
        while upper > lower, Self.isSpace(units[upper - 1]) { upper -= 1 }
        guard lower < upper else { return nil }
        let trimmed = lower == 0 && upper == units.count ? text : String(decoding: units[lower..<upper], as: UTF16.self)
        var kept: [PDFTextSpan] = []
        var keptRanges: [NSRange] = []
        for (span, pageRange) in zip(spans, pageRanges) {
            let start = max(span.range.lowerBound, lower) - lower
            let end = min(span.range.upperBound, upper) - lower
            guard start < end else { continue }
            kept.append(PDFTextSpan(range: start..<end, style: span.style))
            keptRanges.append(pageRange)
        }
        return (PDFTextLine(text: trimmed, box: box, spans: kept), keptRanges)
    }

    private static func isSpace(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0xA0 || unit == 0x3000 || (0x2000...0x200A).contains(unit)
    }
}

extension CGRect {
    var isFiniteRect: Bool {
        !isNull && !isInfinite && origin.x.isFinite && origin.y.isFinite && size.width.isFinite && size.height.isFinite
    }
}
