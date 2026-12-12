import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import PDFImport

enum FixtureError: Error {
    case cannotCreate(String)
}

/// One stretch of a line in one style.
struct Segment {
    var text: String
    var font = "Times-Roman"
    var size: CGFloat = 11
    var color: CGColor?
    /// Points the baseline is raised (negative: lowered).
    var baselineShift: CGFloat = 0
}

/// Writes PDFs for the tests: text set with CoreText into a CGContext PDF context, the way
/// layout programs write it (each line drawn at its place, no paragraph structure). All
/// text is made up for the tests.
final class PDFWriter {
    let width: CGFloat
    let height: CGFloat
    private let data = NSMutableData()
    private let context: CGContext
    private var pageOpen = false
    private(set) var pageCount = 0

    init(width: CGFloat = 420, height: CGFloat = 600, title: String? = nil, author: String? = nil) throws {
        self.width = width
        self.height = height
        var box = CGRect(x: 0, y: 0, width: width, height: height)
        var info: [CFString: Any] = [:]
        if let title { info[kCGPDFContextTitle] = title }
        if let author { info[kCGPDFContextAuthor] = author }
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary)
        else { throw FixtureError.cannotCreate("PDF context") }
        self.context = context
    }

    func beginPage() {
        if pageOpen { endPage() }
        context.beginPDFPage(nil)
        pageOpen = true
        pageCount += 1
    }

    func endPage() {
        guard pageOpen else { return }
        context.endPDFPage()
        pageOpen = false
    }

    /// Draws one line with its baseline at `y`. Segments with a baseline shift are drawn one
    /// by one; otherwise the line is set as one, justified to `justifiedWidth` when given.
    func draw(_ segments: [Segment], x: CGFloat, y: CGFloat, justifiedWidth: CGFloat? = nil) {
        if segments.contains(where: { $0.baselineShift != 0 }) {
            var position = x
            for segment in segments {
                let line = CTLineCreateWithAttributedString(Self.attributed([segment]))
                context.textPosition = CGPoint(x: position, y: y + segment.baselineShift)
                CTLineDraw(line, context)
                position += CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            }
            return
        }
        var line = CTLineCreateWithAttributedString(Self.attributed(segments))
        if let justifiedWidth, let justified = CTLineCreateJustifiedLine(line, 1.0, Double(justifiedWidth)) {
            line = justified
        }
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, context)
    }

    func draw(_ text: String, x: CGFloat, y: CGFloat, font: String = "Times-Roman", size: CGFloat = 11, color: CGColor? = nil) {
        draw([Segment(text: text, font: font, size: size, color: color)], x: x, y: y)
    }

    /// Draws text centered on the page.
    func drawCentered(_ text: String, y: CGFloat, font: String = "Times-Roman", size: CGFloat = 11) {
        let line = CTLineCreateWithAttributedString(Self.attributed([Segment(text: text, font: font, size: size)]))
        let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        context.textPosition = CGPoint(x: (width - lineWidth) / 2, y: y)
        CTLineDraw(line, context)
    }

    /// Draws a picture with no text: a gradient of filled boxes.
    func drawPicture(in rect: CGRect) {
        for step in 0..<20 {
            let share = CGFloat(step) / 20
            context.setFillColor(CGColor(srgbRed: share, green: 0.4, blue: 1 - share, alpha: 1))
            context.fill(CGRect(x: rect.minX, y: rect.minY + rect.height * share, width: rect.width, height: rect.height / 20))
        }
    }

    func finish() -> Data {
        endPage()
        context.closePDF()
        return data as Data
    }

    static func width(of text: String, font: String = "Times-Roman", size: CGFloat = 11) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed([Segment(text: text, font: font, size: size)])), nil, nil, nil))
    }

    static func attributed(_ segments: [Segment]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for segment in segments {
            var attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(segment.font as CFString, segment.size, nil),
            ]
            if let color = segment.color {
                attributes[NSAttributedString.Key(kCTForegroundColorAttributeName as String)] = color
            }
            result.append(NSAttributedString(string: segment.text, attributes: attributes))
        }
        return result
    }

    /// Breaks a paragraph into lines that fit `width` (the first `firstIndent` narrower),
    /// trailing spaces trimmed.
    static func lines(of text: String, font: String = "Times-Roman", size: CGFloat = 11, width: CGFloat, firstIndent: CGFloat = 0) -> [String] {
        let attributed = attributed([Segment(text: text, font: font, size: size)])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        let utf16 = Array(text.utf16)
        var lines: [String] = []
        var start = 0
        while start < utf16.count {
            let available = Double(width - (lines.isEmpty ? firstIndent : 0))
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, available))
            let end = min(start + count, utf16.count)
            let line = String(decoding: utf16[start..<end], as: UTF16.self)
            lines.append(String(line.reversed().drop(while: { $0 == " " }).reversed()))
            start = end
        }
        return lines
    }
}

/// Lays blocks of text out over pages, with a running head at the top of each page and the
/// page number at the bottom, and remembers where each heading went. `set` may be called
/// again to go on; `PDFWriter.finish()` closes the last page.
struct BookTypesetter {
    enum Block {
        /// A heading, centered, in a larger bold face.
        case heading(String, size: CGFloat = 18)
        /// A paragraph broken to the measure, justified, its first line indented.
        case paragraph(String)
        /// A paragraph already broken into lines (to place hyphens), set ragged.
        case lines([String], indent: Bool = true)
        /// A Chinese paragraph, its first line indented two full-width spaces.
        case chinese(String)
        /// One line of styled segments.
        case line([Segment], LineAlignment = .indented)
        /// A paragraph opening with a drop cap two lines high.
        case dropCap(String)
        /// Space of one blank line.
        case gap
        case pageBreak
    }

    enum LineAlignment {
        case indented, flush, centered, trailing
    }

    struct Placement: Equatable {
        var text: String
        /// 0-based page.
        var page: Int
        /// A little above the top of the heading's letters.
        var top: CGFloat
    }

    let writer: PDFWriter
    var left: CGFloat = 50
    var measure: CGFloat = 320
    var top: CGFloat = 540
    var bottom: CGFloat = 60
    var pitch: CGFloat = 14
    var bodySize: CGFloat = 11
    var indent: CGFloat = 22
    var font = "Times-Roman"
    var chineseFont = "PingFangSC-Regular"
    /// The running head of a 1-based page, or nil for none.
    var header: (Int) -> String? = { $0 % 2 == 0 ? "A TEST BOOK" : "Made-Up Chapters" }
    /// The footer of a 1-based page.
    var footer: (Int) -> String? = { "\($0)" }
    private(set) var placements: [Placement] = []
    private var y: CGFloat = 0
    private var started = false

    init(writer: PDFWriter) {
        self.writer = writer
    }

    mutating func set(_ blocks: [Block]) {
        for block in blocks {
            switch block {
            case .heading(let text, let size):
                if !started || y - size * 2 < bottom { newPage() } else { y -= pitch }
                let baseline = y - size + bodySize
                placements.append(Placement(text: text, page: writer.pageCount - 1, top: baseline + size))
                writer.drawCentered(text, y: baseline, font: "Times-Bold", size: size)
                y -= size + pitch
            case .paragraph(let text):
                let lines = PDFWriter.lines(of: text, font: font, size: bodySize, width: measure, firstIndent: indent)
                for (index, line) in lines.enumerated() {
                    let last = index == lines.count - 1
                    let x = left + (index == 0 ? indent : 0)
                    let width = measure - (index == 0 ? indent : 0)
                    nextLine()
                    writer.draw([Segment(text: line, font: font, size: bodySize)], x: x, y: y, justifiedWidth: last ? nil : width)
                }
            case .lines(let lines, let indented):
                for (index, line) in lines.enumerated() {
                    nextLine()
                    writer.draw(line, x: left + (index == 0 && indented ? indent : 0), y: y, font: font, size: bodySize)
                }
            case .chinese(let text):
                let lines = PDFWriter.lines(of: "\u{3000}\u{3000}" + text, font: chineseFont, size: bodySize, width: measure)
                for line in lines {
                    nextLine()
                    writer.draw(line, x: left, y: y, font: chineseFont, size: bodySize)
                }
            case .line(let segments, let alignment):
                nextLine()
                let width = segments.reduce(CGFloat(0)) { $0 + PDFWriter.width(of: $1.text, font: $1.font, size: $1.size) }
                let x: CGFloat
                switch alignment {
                case .indented: x = left + indent
                case .flush: x = left
                case .centered: x = left + (measure - width) / 2
                case .trailing: x = left + measure - width
                }
                writer.draw(segments, x: x, y: y)
            case .dropCap(let text):
                let capSize: CGFloat = 30
                let cap = String(text.prefix(1))
                let capWidth = PDFWriter.width(of: cap, font: font, size: capSize) + 3
                let rest = String(text.dropFirst())
                // Two short lines beside the cap, then the full measure.
                let beside = PDFWriter.lines(of: rest, font: font, size: bodySize, width: measure - capWidth)
                let firstTwo = Array(beside.prefix(2))
                let consumed = firstTwo.joined(separator: " ").count + (firstTwo.count > 1 ? 1 : 0)
                let remainder = String(rest.dropFirst(min(consumed, rest.count))).trimmingCharacters(in: .whitespaces)
                let after = remainder.isEmpty ? [] : PDFWriter.lines(of: remainder, font: font, size: bodySize, width: measure)
                for (index, line) in firstTwo.enumerated() {
                    nextLine()
                    if index == 1 { writer.draw(cap, x: left, y: y, font: font, size: capSize) }
                    writer.draw([Segment(text: line, font: font, size: bodySize)], x: left + capWidth, y: y, justifiedWidth: measure - capWidth)
                }
                for (index, line) in after.enumerated() {
                    nextLine()
                    let last = index == after.count - 1
                    writer.draw([Segment(text: line, font: font, size: bodySize)], x: left, y: y, justifiedWidth: last ? nil : measure)
                }
            case .gap:
                y -= pitch
            case .pageBreak:
                newPage()
            }
        }
    }

    private mutating func nextLine() {
        if !started || y - pitch < bottom { newPage() } else { y -= pitch }
    }

    private mutating func newPage() {
        writer.beginPage()
        started = true
        let number = writer.pageCount
        if let header = header(number) { writer.drawCentered(header, y: 570, size: 9) }
        if let footer = footer(number) { writer.drawCentered(footer, y: 30, size: 9) }
        y = top
    }
}

enum PDFFixtures {
    /// Writes data to a temporary file, runs the body with it, and removes it again.
    static func withFile<T>(_ data: Data, extension pathExtension: String = "pdf", _ body: (URL) throws -> T) throws -> T {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nh-pdf-test-\(UUID().uuidString).\(pathExtension)")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try body(url)
    }

    static func withBook<T>(_ data: Data, _ body: (PDFBook) throws -> T) throws -> T {
        try withFile(data) { try body(PDFBook(url: $0)) }
    }

    /// A one-page PDF written byte by byte whose trailer names an encryption dictionary under
    /// `handler` ("Standard" for a password, any other name for a DRM scheme), with `extra`
    /// entries in it before the handler. Its page's content is bytes no reader without the
    /// key can decode, as an encrypted file's are. With `direct`, the dictionary is in the
    /// trailer itself rather than an object of its own.
    static func encrypted(handler: String, extra: String = "", direct: Bool = false) -> Data {
        let dictionary = "<< \(extra)/Filter /\(handler) /V 2 /R 3 /Length 128 >>"
        let content = (0..<64).map { UInt8(truncatingIfNeeded: $0 &* 151 &+ 17) }
        var objects: [Data] = [
            Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 420 600] /Contents 4 0 R >>".utf8),
            Data("<< /Length \(content.count) /Filter /FlateDecode >>\nstream\n".utf8) + Data(content)
                + Data("\nendstream".utf8),
        ]
        if !direct { objects.append(Data(dictionary.utf8)) }
        var file = Data("%PDF-1.6\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(file.count)
            file += Data("\(index + 1) 0 obj\n".utf8) + object + Data("\nendobj\n".utf8)
        }
        let crossReference = file.count
        file += Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8)
        for offset in offsets { file += Data(String(format: "%010d 00000 n \n", offset).utf8) }
        let encrypt = direct ? dictionary : "\(objects.count) 0 R"
        file += Data("""
            trailer
            << /Size \(objects.count + 1) /Root 1 0 R /Encrypt \(encrypt) \
            /ID [<00112233445566778899AABBCCDDEEFF> <00112233445566778899AABBCCDDEEFF>] >>
            startxref
            \(crossReference)
            %%EOF

            """.utf8)
        return file
    }

    /// The document with an outline added through PDFKit and written out again. PDFKit
    /// writes an outline only for a document it assembled itself, so the pages are copied
    /// into a new one first.
    static func addingOutline(to data: Data, _ build: (PDFDocument) -> PDFOutline) throws -> Data {
        let source = try #require(PDFDocument(data: data))
        let document = PDFDocument()
        for index in 0..<source.pageCount {
            let page = try #require(source.page(at: index)?.copy() as? PDFPage)
            document.insert(page, at: index)
        }
        document.documentAttributes = source.documentAttributes
        document.outlineRoot = build(document)
        return try #require(document.dataRepresentation())
    }

    static func bookmark(_ title: String, page: PDFPage?, top: CGFloat?, children: [PDFOutline] = []) -> PDFOutline {
        let item = PDFOutline()
        item.label = title
        if let page {
            item.destination = PDFDestination(page: page, at: CGPoint(x: 0, y: top ?? kPDFDestinationUnspecifiedValue))
        }
        for (index, child) in children.enumerated() { item.insertChild(child, at: index) }
        return item
    }

    static func outline(_ items: [PDFOutline]) -> PDFOutline {
        let root = PDFOutline()
        for (index, item) in items.enumerated() { root.insertChild(item, at: index) }
        return root
    }
}

/// A deterministic random source (SplitMix64) for the fuzz tests.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
