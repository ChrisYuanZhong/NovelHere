import CoreModel
import Foundation
import Testing
import TXTImport
@testable import RichTextImport

/// Random documents through the splitter with small limits, so every path (headings at every
/// level, the chapter rules, refinement, parts, cut paragraphs) runs on odd input.
@Suite struct ChapterSplitterFuzzTests {
    private static let words = [
        "第一章 开始", "Chapter 2", "第一卷 黄雀", "目录", "Text.", "A longer sentence. And more!", "夜色深沉。", "\u{FFFC}", "  ", "x",
    ]
    private static let kinds: [ChapterContent.StyleRun.Kind] = [
        .strong, .emphasis, .textScale(1.3), .color(ReaderColor(hex: 0x123456)), .noIndent, .alignment(.center),
        .block(.quote, accent: nil), .superscript,
    ]

    @Test(arguments: 0..<200)
    func randomDocuments(seed: Int) {
        var rng = SplitMix64(seed: UInt64(seed) &* 0x9E37)
        var builder = ChapterTextBuilder()
        var attachments = 0
        for _ in 0..<Int.random(in: 0...40, using: &rng) {
            let start = builder.rawLength
            for _ in 0..<Int.random(in: 1...12, using: &rng) {
                let word = Self.words[Int.random(in: 0..<Self.words.count, using: &rng)]
                if word == "\u{FFFC}" {
                    builder.appendAttachment(resourceName: "image-\(attachments).png")
                    attachments += 1
                } else {
                    builder.append(word + (Bool.random(using: &rng) ? " " : ""))
                }
            }
            if Int.random(in: 0..<4, using: &rng) == 0 {
                builder.addRun(.heading(level: Int.random(in: 1...3, using: &rng)), from: start)
            }
            if Bool.random(using: &rng) { builder.addAnchor("a\(start)") }
            builder.breakParagraph()
        }
        let length = builder.rawLength
        for _ in 0..<Int.random(in: 0...20, using: &rng) where length > 0 {
            let lower = Int.random(in: 0..<length, using: &rng)
            let upper = Int.random(in: lower...length, using: &rng)
            builder.addRun(Self.kinds[Int.random(in: 0..<Self.kinds.count, using: &rng)], range: lower..<upper)
        }
        let document = RichDocument(builder.finish())
        let settings = ChapterSplitter.Settings(
            splitLength: Int.random(in: 10...60, using: &rng), maxChapterLength: Int.random(in: 30...150, using: &rng))
        let result = ChapterSplitter.split(document, settings: settings)

        #expect(result.chapters.isEmpty == document.text.isEmpty)
        #expect(result.chapters.reduce(0) { $0 + $1.attachments.count } == document.attachments.count)
        for chapter in result.chapters {
            let count = chapter.text.utf16.count
            #expect(count > 0)
            #expect(TextNormalizer.isNormalized(chapter.text))
            #expect(document.text.contains(chapter.text))
            #expect(chapter.styleRuns.allSatisfy { !$0.range.isEmpty && $0.range.lowerBound >= 0 && $0.range.upperBound <= count })
            let units = Array(chapter.text.utf16)
            #expect(chapter.attachments.allSatisfy { units.indices.contains($0.utf16Offset) && units[$0.utf16Offset] == 0xFFFC })
        }
        #expect(result.toc.allSatisfy { result.chapters.indices.contains($0.chapterIndex) })
        #expect(zip(result.toc, result.toc.dropFirst()).allSatisfy { $0.position <= $1.position })
        #expect(result.anchors.values.allSatisfy { result.chapters.indices.contains($0.chapterIndex) })
        // The first chapter never runs on from anything, and every titled chapter starts a stretch.
        let continuations = TXTBook.continuations(chapterCount: result.chapters.count, toc: result.toc)
        #expect(continuations.first != true)
        for entry in result.toc where !entry.title.isEmpty && entry.utf16Offset == 0 {
            #expect(!continuations[entry.chapterIndex])
        }
    }
}
