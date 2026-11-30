import CoreGraphics
import CoreModel
import Foundation
import Testing
@testable import ReaderLayout

/// A slice of a column set for showing (PLAN 4.5 Scroll and Scroll (Infinite)): its lines
/// sit where the column has them, its marks split at seams as one frame's would, a point
/// finds the character under it, and it draws text alone on a transparent background.
@Suite struct ColumnSliceTests {
    static let height: CGFloat = 400

    static func slices(_ column: ChapterColumn) -> [ColumnSliceRange] {
        column.slices(overlapping: (column.top - 100)..<(column.bottom + 100), height: height)
    }

    @Test(arguments: ColumnFixture.Kind.allCases)
    func aSlicesLinesAreTheColumnsLessTheBandsTop(_ kind: ColumnFixture.Kind) throws {
        let text = ColumnFixture.text(kind)
        let column = ColumnFixture.column(text, around: text.length / 3)
        let slices = Self.slices(column)
        var worst: CGFloat = 0
        for range in slices {
            let slice = ColumnSlice(text: text, column: column, slice: range, spec: Fixture.phone)
            let expected = range.lines.map { column.lines[$0] }
            #expect(slice.lines.map(\.range) == expected.map(\.range), "slice \(range.index)")
            #expect(slice.size == CGSize(width: Fixture.phone.size.width, height: range.band.upperBound - range.band.lowerBound))
            for (line, wanted) in zip(slice.lines, expected) {
                worst = max(worst, abs(line.baseline - (wanted.baseline - range.band.lowerBound)))
                worst = max(worst, abs(line.rect.minY - (wanted.top - range.band.lowerBound)))
                worst = max(worst, abs(line.rect.maxY - (wanted.bottom - range.band.lowerBound)))
                #expect(line.rect.minX >= Fixture.phone.textRect.minX - 0.5)
                #expect(line.rect.maxX <= Fixture.phone.textRect.maxX + 0.5)
            }
        }
        #expect(worst <= 0.01, "\(kind): off by \(worst) pt")
    }

    /// A sentence across the seam of two slices: the first slice's rects, then the
    /// second's, are the rects one frame of both slices' lines gives it, in column
    /// coordinates.
    @Test func highlightRectsAcrossASeamAreOneFramesSplit() throws {
        let text = ColumnFixture.text(.plain)
        let column = ColumnFixture.column(text, around: 0)
        let slices = Self.slices(column)
        var checked = 0
        for (first, second) in zip(slices, slices.dropFirst()) {
            let last = column.lines[first.lines.upperBound - 1]
            let next = column.lines[second.lines.lowerBound]
            guard let sentence = text.sentenceRange(containing: last.range.lowerBound),
                sentence.lowerBound >= last.range.lowerBound, sentence.upperBound > next.range.lowerBound,
                sentence.lowerBound >= column.lines[first.lines.lowerBound].range.lowerBound,
                sentence.upperBound <= column.lines[second.lines.upperBound - 1].range.upperBound
            else { continue }
            let whole = PageFrame(
                text: text, page: Page(range: column.lines[first.lines.lowerBound].range.lowerBound
                    ..< column.lines[second.lines.upperBound - 1].range.upperBound),
                spec: Fixture.phone)
            let toColumn = column.lines[first.lines.lowerBound].baseline - whole.lines[0].baseline
            let expected = whole.highlightRects(for: sentence).map { $0.offsetBy(dx: 0, dy: toColumn) }
            let upper = ColumnSlice(text: text, column: column, slice: first, spec: Fixture.phone)
            let lower = ColumnSlice(text: text, column: column, slice: second, spec: Fixture.phone)
            let upperRects = upper.highlightRects(for: sentence)
            let lowerRects = lower.highlightRects(for: sentence)
            #expect(!upperRects.isEmpty && !lowerRects.isEmpty)
            let split = upperRects.map { $0.offsetBy(dx: 0, dy: first.band.lowerBound) }
                + lowerRects.map { $0.offsetBy(dx: 0, dy: second.band.lowerBound) }
            #expect(split.count == expected.count)
            for (rect, wanted) in zip(split, expected) {
                #expect(abs(rect.minX - wanted.minX) <= 0.01 && abs(rect.maxX - wanted.maxX) <= 0.01)
                #expect(abs(rect.minY - wanted.minY) <= 0.01 && abs(rect.maxY - wanted.maxY) <= 0.01)
            }
            // Each slice's rects lie in it.
            for rect in upperRects { #expect(rect.minY >= -0.5 && rect.maxY <= upper.size.height + 0.5) }
            for rect in lowerRects { #expect(rect.minY >= -0.5 && rect.maxY <= lower.size.height + 0.5) }
            checked += 1
        }
        #expect(checked > 10)
    }

    /// The middle of every character's highlight finds that character again.
    @Test func hitTestingRoundTrips() throws {
        let text = ColumnFixture.text(.headings)
        let column = ColumnFixture.column(text, around: text.length / 2)
        let all = units(text)
        var checked = 0
        for range in Self.slices(column).prefix(10) {
            let slice = ColumnSlice(text: text, column: column, slice: range, spec: Fixture.phone)
            var offset = slice.lines.first!.range.lowerBound
            while offset < slice.lines.last!.range.upperBound {
                let width = UTF16.isLeadSurrogate(all[offset]) ? 2 : 1
                defer { offset += width }
                if all[offset] == 0x0A { continue }
                guard let rect = slice.highlightRects(for: offset..<(offset + width)).first else {
                    // Only a space hanging past a line's end has no room on the line.
                    #expect(all[offset] == 0x20, "offset \(offset)")
                    continue
                }
                #expect(slice.offset(at: CGPoint(x: rect.midX, y: rect.midY)) == offset, "offset \(offset)")
                checked += 1
            }
        }
        #expect(checked > 1_000)
    }

    @Test func drawingLeavesEverythingButTextAndMarksTransparent() throws {
        let text = ColumnFixture.text(.plain)
        let column = ColumnFixture.column(text, around: text.length / 2)
        let range = Self.slices(column)[10]
        let slice = ColumnSlice(text: text, column: column, slice: range, spec: Fixture.phone)
        let line = slice.lines[1]
        let sentence = try #require(text.sentenceRange(containing: line.range.lowerBound))
        let blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        let drawn = DrawnSlice(slice, highlights: [PageHighlight(range: sentence, color: blue)])

        // Nothing in the margins, top to bottom.
        let column0 = Fixture.phone.textRect
        for y in 0..<drawn.height {
            for x in [2, Int(column0.minX) - 4, Int(column0.maxX) + 4, drawn.width - 2] {
                #expect(drawn.pixel(x: x, y: y).alpha == 0, "(\(x), \(y))")
            }
        }
        // Text ink (#1F1F1F) in a line without the highlight.
        let other = try #require(slice.lines.first { !$0.range.overlaps(sentence) })
        var ink = 0
        for y in Int(other.rect.minY)..<Int(other.rect.maxY) {
            for x in Int(other.rect.minX)..<Int(other.rect.maxX) {
                let pixel = drawn.pixel(x: x, y: y)
                if pixel.alpha > 200, pixel.red < 0x60, pixel.blue < 0x60 { ink += 1 }
            }
        }
        #expect(ink > 100)
        // The highlight, opaque, behind the sentence.
        let rect = try #require(slice.highlightRects(for: sentence).first)
        let marked = drawn.pixel(x: Int(rect.minX) + 1, y: Int(rect.minY) + 1)
        #expect(marked.alpha == 255 && marked.blue > 200 && marked.red < 40)
    }

    /// A picture in a line is listed by the slice that holds it, in slice coordinates, and
    /// drawn upright there.
    @Test func aSliceListsAndDrawsItsPictures() throws {
        let text = ColumnFixture.text(.inlinePictures)
        let column = ColumnFixture.column(text, around: 0)
        let offset = try #require(text.pictures.keys.min())
        let index = try #require(column.lineIndex(containing: offset))
        let slices = Self.slices(column)
        let range = try #require(slices.first { $0.lines.contains(index) })
        let slice = ColumnSlice(text: text, column: column, slice: range, spec: Fixture.phone)
        let picture = try #require(slice.pictures.first)
        #expect(slice.pictures.map(\.name) == ["inline.png"])
        #expect(picture.rect.size == CGSize(width: 120, height: 80))
        #expect(CGRect(origin: .zero, size: slice.size).contains(picture.rect))
        #expect(picture.rect.maxY <= slice.lines.first { $0.range.contains(offset) }!.baseline + 0.01)
        let drawn = DrawnSlice(slice, pictures: ["inline.png": ColumnFixture.inline])
        let top = drawn.pixel(x: Int(picture.rect.midX), y: Int(picture.rect.minY) + 10)
        let bottom = drawn.pixel(x: Int(picture.rect.midX), y: Int(picture.rect.maxY) - 10)
        #expect(top.red > 200 && top.green < 60 && top.alpha == 255)
        #expect(bottom.green > 200 && bottom.red < 60)
        // Its neighbors lay that line out too, but list only pictures on lines of their own.
        for neighbor in slices where neighbor.lines.upperBound == range.lines.lowerBound
            || neighbor.lines.lowerBound == range.lines.upperBound
        {
            let other = ColumnSlice(text: text, column: column, slice: neighbor, spec: Fixture.phone)
            for picture in other.pictures {
                #expect(other.lines.contains { $0.rect.minY - 0.5 <= picture.rect.minY && picture.rect.maxY <= $0.baseline + 0.5 })
            }
        }
    }
}

/// A slice drawn the way a `UIView` draws it (origin at the top left, y downward) on a
/// transparent bitmap, read back pixel by pixel.
struct DrawnSlice {
    let context: CGContext
    let width: Int
    let height: Int

    init(_ slice: ColumnSlice, highlights: [PageHighlight] = [], pictures: [String: CGImage] = [:]) {
        width = Int(slice.size.width)
        height = Int(slice.size.height.rounded(.up))
        context = Fixture.bitmap(width: width, height: height)
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        slice.draw(in: context, highlights: highlights, pictures: pictures)
    }

    /// The pixel at slice point (x, y), as 0...255 premultiplied red, green, blue and alpha.
    func pixel(x: Int, y: Int) -> (red: Int, green: Int, blue: Int, alpha: Int) {
        let data = context.data!.assumingMemoryBound(to: UInt8.self)
        let index = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
        return (Int(data[index]), Int(data[index + 1]), Int(data[index + 2]), Int(data[index + 3]))
    }
}
