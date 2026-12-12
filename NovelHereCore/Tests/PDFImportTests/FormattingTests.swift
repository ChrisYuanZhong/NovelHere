import CoreGraphics
import CoreModel
import Foundation
import Testing
@testable import PDFImport

/// The book's own formatting (decision 70), from what PDFKit reports of the fonts, sizes,
/// colors and places of the text.
@Suite struct FormattingTests {
    typealias Run = ChapterContent.StyleRun

    static func text(_ text: String, _ font: String = "Times-Roman", size: CGFloat = 11, color: CGColor? = nil, shift: CGFloat = 0) -> Segment {
        Segment(text: text, font: font, size: size, color: color, baselineShift: shift)
    }

    /// A page of body text with formatted lines among the paragraphs.
    static func formattedBook() throws -> Data {
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        typesetter.header = { _ in nil }
        typesetter.set([
            .heading("Chapter One", size: 20),
            .paragraph(SampleText.english[0]),
            .line([text("She found the "), text("brass key", "Times-Bold"), text(" under an "), text("old", "Times-Italic"), text(" mat.")]),
            .line([
                text("The "), text("red", color: CGColor(srgbRed: 0.85, green: 0.1, blue: 0.1, alpha: 1)), text(" boat and the "),
                text("gray", color: CGColor(srgbRed: 0.4, green: 0.4, blue: 0.4, alpha: 1)), text(" one came in."),
            ]),
            .line([text("Some words were "), text("printed larger", size: 14), text(" than the rest.")]),
            .line([text("The keeper wrote it down"), text("1", size: 7, shift: 4), text(" in the ledger.")]),
            .line([text("Water is H"), text("2", size: 7, shift: -2.5), text("O, as everyone knows.")]),
            .heading("The Harbor", size: 14),
            .paragraph(SampleText.english[1]),
            .line([text("* * *")], .centered),
            .paragraph(SampleText.english[2]),
            .line([text("The End of the Story")], .centered),
            .line([text("Signed, the Keeper")], .trailing),
            .dropCap(SampleText.english[3]),
            .paragraph(SampleText.english[4]),
        ])
        return writer.finish()
    }

    /// The kinds of the runs that cover exactly `substring`, found inside `context`.
    static func runs(_ chapter: ChapterContent, covering substring: String, in context: String? = nil) -> [Run.Kind] {
        let text = chapter.text as NSString
        let contextRange = text.range(of: context ?? substring)
        guard contextRange.location != NSNotFound else { return [] }
        let found = (text.substring(with: contextRange) as NSString).range(of: substring)
        guard found.location != NSNotFound else { return [] }
        let lower = contextRange.location + found.location
        return chapter.styleRuns.filter { $0.range == lower..<lower + found.length }.map(\.kind)
    }

    @Test func formattingBecomesRuns() throws {
        try PDFFixtures.withBook(Self.formattedBook()) { book in
            #expect(book.chapterCount == 1)
            let chapter = try book.chapter(at: 0)
            let paragraphs = chapter.text.split(separator: "\n").map(String.init)
            #expect(paragraphs == [
                "Chapter One",
                SampleText.english[0],
                "She found the brass key under an old mat.",
                "The red boat and the gray one came in.",
                "Some words were printed larger than the rest.",
                "The keeper wrote it down1 in the ledger.",
                "Water is H2O, as everyone knows.",
                "The Harbor",
                SampleText.english[1],
                "* * *",
                SampleText.english[2],
                "The End of the Story",
                "Signed, the Keeper",
                SampleText.english[3],
                SampleText.english[4],
            ])

            // Headings by size rank: 20 pt is level 1, 14 pt level 2; both centered.
            #expect(Set(Self.runs(chapter, covering: "Chapter One")) == [.heading(level: 1), .alignment(.center)])
            #expect(Set(Self.runs(chapter, covering: "The Harbor")) == [.heading(level: 2), .alignment(.center)])
            #expect(Self.runs(chapter, covering: "brass key") == [.strong])
            #expect(Self.runs(chapter, covering: "old", in: "an old mat") == [.emphasis])
            let red = try #require(Self.runs(chapter, covering: "red", in: "The red boat").first)
            guard case .color(let color) = red else {
                Issue.record("no color run: \(red)")
                return
            }
            #expect(color.red > 0.75 && color.green < 0.25 && color.blue < 0.25)
            #expect(Self.runs(chapter, covering: "gray", in: "the gray one").isEmpty)
            #expect(Self.runs(chapter, covering: "printed larger") == [.textScale(1.27)])
            #expect(Self.runs(chapter, covering: "1 in").isEmpty)
            let marker = try #require(chapter.text.range(of: "down1"))
            let markerOffset = chapter.text.utf16.distance(from: chapter.text.utf16.startIndex, to: marker.upperBound) - 1
            #expect(chapter.styleRuns.contains(Run(range: markerOffset..<markerOffset + 1, kind: .superscript)))
            let formula = try #require(chapter.text.range(of: "H2O"))
            let digit = chapter.text.utf16.distance(from: chapter.text.utf16.startIndex, to: formula.lowerBound) + 1
            #expect(chapter.styleRuns.contains(Run(range: digit..<digit + 1, kind: .subscript)))
            #expect(Self.runs(chapter, covering: "* * *") == [.alignment(.center)])
            #expect(Self.runs(chapter, covering: "The End of the Story") == [.alignment(.center)])
            #expect(Self.runs(chapter, covering: "Signed, the Keeper") == [.alignment(.trailing)])
            // The drop cap is part of its word and gets no size of its own.
            #expect(!chapter.styleRuns.contains { $0.range.lowerBound == (chapter.text as NSString).range(of: SampleText.english[3]).location })
            // Body paragraphs carry nothing.
            #expect(Self.runs(chapter, covering: SampleText.english[0]).isEmpty)
            let kinds = Set(chapter.styleRuns.map(\.kind))
            #expect(!kinds.contains { if case .textScale = $0 { $0 != .textScale(1.27) } else { false } })
        }
    }

    /// A book set in a colored, bold face throughout marks neither.
    @Test func theBodysOwnStyleIsNoRun() throws {
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        typesetter.header = { _ in nil }
        typesetter.font = "Times-Bold"
        typesetter.set(SampleText.english.prefix(3).map { .paragraph($0) })
        try PDFFixtures.withBook(writer.finish()) { book in
            let chapter = try book.chapter(at: 0)
            #expect(chapter.text == SampleText.english.prefix(3).joined(separator: "\n"))
            #expect(chapter.styleRuns.isEmpty)
        }
    }
}
