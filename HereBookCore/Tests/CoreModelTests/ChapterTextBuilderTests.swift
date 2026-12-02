import Foundation
import Testing
import CoreModel

@Suite struct ChapterTextBuilderTests {
    typealias Run = ChapterContent.StyleRun

    @Test func offsetsFollowTheTextThroughNormalization() {
        var builder = ChapterTextBuilder()
        builder.append("  \u{3000}Title  ")
        builder.addRun(.heading(level: 1), from: 0)
        builder.breakParagraph()
        builder.breakParagraph()
        builder.addAnchor("p1")
        builder.append("Some   ")
        let start = builder.rawLength
        builder.append("red")
        builder.addRun(.color(ReaderColor(hex: 0xFF0000)), from: start)
        builder.append(" words.\nNext line")
        builder.appendAttachment(resourceName: "images/a.png", altText: "  A  picture ")
        let chapter = builder.finish()

        #expect(chapter.text == "Title\nSome red words.\nNext line\u{FFFC}")
        #expect(chapter.styleRuns == [
            Run(range: 0..<5, kind: .heading(level: 1)),
            Run(range: 11..<14, kind: .color(ReaderColor(hex: 0xFF0000))),
        ])
        #expect(chapter.anchors == ["p1": 6])
        #expect(chapter.attachments == [ChapterContent.Attachment(utf16Offset: 31, resourceName: "images/a.png", altText: "A picture")])
        #expect(builder.hasContent)
    }

    @Test func paragraphKindsCoverWholeParagraphs() {
        var builder = ChapterTextBuilder()
        builder.append("First paragraph\nSecond ")
        let start = builder.rawLength
        builder.append("centered")
        builder.addRun(.alignment(.center), from: start)
        builder.append(" part\nThird")
        let chapter = builder.finish()
        #expect(chapter.styleRuns == [Run(range: 16..<36, kind: .alignment(.center))])
    }

    @Test func storedDropsEmptyRunsAndSortsEnclosingFirst() {
        let text = "abc\ndef"
        let runs = Run.stored(
            [
                Run(range: 5..<6, kind: .strong),
                Run(range: 2..<2, kind: .emphasis),
                Run(range: 4..<7, kind: .underline),
                Run(range: 5..<6, kind: .block(.quote, accent: nil)),
                Run(range: 6..<40, kind: .emphasis),
            ], in: text)
        #expect(runs == [
            Run(range: 4..<7, kind: .underline),
            Run(range: 4..<7, kind: .block(.quote, accent: nil)),
            Run(range: 5..<6, kind: .strong),
            Run(range: 6..<7, kind: .emphasis),
        ])
    }

    @Test func surrogatePairsCountTwoUnits() {
        var builder = ChapterTextBuilder()
        builder.append("𠀀x")
        let start = builder.rawLength
        builder.append("y")
        builder.addRun(.strong, from: start)
        #expect(builder.finish().styleRuns == [Run(range: 3..<4, kind: .strong)])
    }

    @Test func emptyBuilderMakesEmptyChapter() {
        var builder = ChapterTextBuilder()
        builder.append("   \n\n ")
        builder.breakParagraph()
        #expect(!builder.hasContent)
        #expect(builder.finish().text == "")
    }

    /// Stored runs written before decision 70 decode unchanged, and the new kinds round-trip.
    @Test func styleKindsDecodeOldRowsAndRoundTripNewOnes() throws {
        let old = #"[{"range":[0,3],"kind":{"heading":{"level":2}}},{"range":[1,2],"kind":{"strong":{}}}]"#
        let decoded = try JSONDecoder().decode([Run].self, from: Data(old.utf8))
        #expect(decoded == [Run(range: 0..<3, kind: .heading(level: 2)), Run(range: 1..<2, kind: .strong)])

        let new: [Run] = [
            Run(range: 0..<1, kind: .color(ReaderColor(hex: 0x4169E1))),
            Run(range: 0..<1, kind: .textScale(1.05)),
            Run(range: 0..<1, kind: .alignment(.trailing)),
            Run(range: 0..<1, kind: .block(.box, accent: ReaderColor(hex: 0xC0392B))),
            Run(range: 0..<1, kind: .block(.quote, accent: nil)),
            Run(range: 0..<1, kind: .subscript),
        ]
        #expect(try JSONDecoder().decode([Run].self, from: JSONEncoder().encode(new)) == new)
    }
}
