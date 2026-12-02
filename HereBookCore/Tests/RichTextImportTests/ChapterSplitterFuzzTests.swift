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

    /// Random documents that refer to random notes, some never referred to, some with
    /// pictures, headings and sizes of their own.
    @Test(arguments: 0..<200)
    func randomDocumentsWithNotes(seed: Int) {
        var rng = SplitMix64(seed: UInt64(seed) &* 0x51ED)
        var builder = ChapterTextBuilder()
        var references = RichDocument.NoteReferences()
        var pictures = 0
        var referred: Set<Int> = []
        for _ in 0..<Int.random(in: 0...40, using: &rng) {
            let start = builder.rawLength
            for _ in 0..<Int.random(in: 1...12, using: &rng) {
                let word = Self.words[Int.random(in: 0..<Self.words.count, using: &rng)]
                if word == "\u{FFFC}" {
                    builder.appendAttachment(resourceName: "image-\(pictures).png")
                    pictures += 1
                } else {
                    builder.append(word + (Bool.random(using: &rng) ? " " : ""))
                }
                if Int.random(in: 0..<6, using: &rng) == 0 {
                    let number = Int.random(in: 1...8, using: &rng)
                    referred.insert(number)
                    builder.addRun(.superscript, range: references.append(number, to: &builder))
                }
            }
            if Int.random(in: 0..<4, using: &rng) == 0 {
                builder.addRun(.heading(level: Int.random(in: 1...3, using: &rng)), from: start)
            }
            builder.breakParagraph()
        }
        var bodies: [Int: RichDocument] = [:]
        var notePictures = 0
        for number in 1...8 where Int.random(in: 0..<5, using: &rng) > 0 {
            var note = ChapterTextBuilder()
            note.append("Note \(number) says")
            if Bool.random(using: &rng) {
                note.appendAttachment(resourceName: "note-\(number).png")
                notePictures += referred.contains(number) ? 1 : 0
            }
            for _ in 0..<Int.random(in: 0...30, using: &rng) {
                note.append(Self.words[Int.random(in: 0..<Self.words.count, using: &rng)].replacingOccurrences(of: "\u{FFFC}", with: "y") + " ")
                if Int.random(in: 0..<8, using: &rng) == 0 { note.breakParagraph() }
            }
            note.addRun(Self.kinds[Int.random(in: 0..<Self.kinds.count, using: &rng)], from: 0)
            note.addRun(.heading(level: 1), range: 0..<4)
            bodies[number] = RichDocument(note.finish())
        }
        let document = references.document(builder.finish(), bodies: bodies)
        let settings = ChapterSplitter.Settings(
            splitLength: Int.random(in: 10...60, using: &rng), maxChapterLength: Int.random(in: 30...150, using: &rng))
        let result = ChapterSplitter.split(document, settings: settings)

        #expect(result.chapters.isEmpty == document.text.isEmpty)
        #expect(result.chapters.reduce(0) { $0 + $1.attachments.count } == document.attachments.count + notePictures)
        for chapter in result.chapters {
            let count = chapter.text.utf16.count
            #expect(count > 0)
            #expect(TextNormalizer.isNormalized(chapter.text))
            // The chapter's own text, before its notes; a part of notes alone has none.
            let notes = chapter.styleRuns.first { $0.kind == .textScale(ChapterSplitter.notesScale) }
            if notes?.range.lowerBound != 0 {
                let end = notes.map { $0.range.lowerBound - 1 } ?? count
                #expect(document.text.contains(String(decoding: Array(chapter.text.utf16)[..<max(end, 0)], as: UTF16.self)))
            }
            #expect(chapter.styleRuns.allSatisfy { !$0.range.isEmpty && $0.range.lowerBound >= 0 && $0.range.upperBound <= count })
            let units = Array(chapter.text.utf16)
            #expect(chapter.attachments.allSatisfy { units.indices.contains($0.utf16Offset) && units[$0.utf16Offset] == 0xFFFC })
        }
        // Every note the text refers to is written once; the others not at all. (A cut inside
        // a long paragraph drops the spaces around it.)
        let all = result.chapters.map(\.text).joined().filter { $0 != " " && $0 != "\n" }
        for number in 1...8 {
            let expected = referred.contains(number) && bodies[number] != nil ? 1 : 0
            #expect(all.components(separatedBy: "Note\(number)says").count - 1 == expected)
        }
        #expect(result.toc.allSatisfy { result.chapters.indices.contains($0.chapterIndex) })
        #expect(zip(result.toc, result.toc.dropFirst()).allSatisfy { $0.position <= $1.position })
        let continuations = TXTBook.continuations(chapterCount: result.chapters.count, toc: result.toc)
        #expect(continuations.first != true)
    }
}
