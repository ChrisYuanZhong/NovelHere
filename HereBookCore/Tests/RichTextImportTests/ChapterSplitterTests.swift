import CoreModel
import Foundation
import Testing
import TXTImport
@testable import RichTextImport

@Suite struct ChapterSplitterTests {
    /// A document from paragraphs; `headings` marks paragraphs as headings of a level.
    private func document(
        _ paragraphs: [String], headings: [Int: Int] = [:], extra: (inout ChapterTextBuilder, [Range<Int>]) -> Void = { _, _ in }
    ) -> RichDocument {
        var builder = ChapterTextBuilder()
        var ranges: [Range<Int>] = []
        for (index, paragraph) in paragraphs.enumerated() {
            let start = builder.rawLength
            builder.append(paragraph)
            ranges.append(start..<builder.rawLength)
            if let level = headings[index] { builder.addRun(.heading(level: level), from: start) }
            builder.breakParagraph()
        }
        extra(&builder, ranges)
        return RichDocument(builder.finish())
    }

    private func body(_ length: Int, seed: UInt64) -> [String] {
        Sample.paragraphs(totalLength: length, seed: seed)
    }

    @Test func longChaptersAreCutAtTheNextHeadingLevel() {
        var paragraphs: [String] = []
        var headings: [Int: Int] = [:]
        func add(_ title: String, level: Int, length: Int) {
            headings[paragraphs.count] = level
            paragraphs.append(title)
            paragraphs += body(length, seed: UInt64(paragraphs.count))
        }
        add("Part One", level: 1, length: 300)
        add("Chapter 1", level: 2, length: 9_000)
        add("Chapter 2", level: 2, length: 9_000)
        add("Chapter 3", level: 2, length: 9_000)
        add("Part Two", level: 1, length: 300)
        add("Chapter 4", level: 2, length: 3_000)
        add("Chapter 5", level: 2, length: 3_000)

        let result = ChapterSplitter.split(document(paragraphs, headings: headings))
        // Part One is too long for one chapter and is cut at its h2s; Part Two is not.
        #expect(result.chapters.map(\.title) == ["Part One", "Chapter 1", "Chapter 2", "Chapter 3", "Part Two"])
        #expect(result.toc.map(\.title) == ["Part One", "Chapter 1", "Chapter 2", "Chapter 3", "Part Two", "Chapter 4", "Chapter 5"])
        #expect(result.toc.map(\.level) == [0, 1, 1, 1, 0, 1, 1])
        #expect(result.toc.map(\.chapterIndex) == [0, 1, 2, 3, 4, 4, 4])
        #expect(result.chapters[0].text.hasPrefix("Part One\n"))
        #expect(result.chapters[1].text.hasPrefix("Chapter 1\n"))
    }

    @Test func partsFollowTheTXTConvention() {
        let paragraphs = ["Front matter."] + ["Chapter 1"] + body(30_000, seed: 1) + ["Chapter 2"] + body(2_000, seed: 2)
        let result = ChapterSplitter.split(document(paragraphs, headings: [1: 2, 1 + body(30_000, seed: 1).count + 1: 2]))
        let titled = result.toc.filter { !$0.title.isEmpty }
        #expect(titled.map(\.title) == ["Chapter 1", "Chapter 2"])
        #expect(result.chapters.count >= 6)
        #expect(result.chapters.dropFirst().dropLast().allSatisfy { $0.title == "Chapter 1" && $0.text.utf16.count <= 6_400 })
        let continuations = TXTBook.continuations(chapterCount: result.chapters.count, toc: result.toc)
        #expect(continuations.first == false)
        #expect(continuations[1] == false)
        #expect(continuations.dropFirst(2).dropLast().allSatisfy { $0 })
        #expect(continuations.last == false)
        // Only the first part carries the heading.
        #expect(result.chapters[1].styleRuns.contains { $0.kind == .heading(level: 2) })
        #expect(!result.chapters[2].styleRuns.contains { $0.kind == .heading(level: 2) })
        // The parts put back together are the text.
        let joined = result.chapters.map(\.text).joined(separator: "\n")
        #expect(joined == paragraphs.joined(separator: "\n"))
    }

    @Test func aParagraphLongerThanAChapterIsCutAfterSentences() {
        let paragraph = body(50_000, seed: 9).joined()
        let result = ChapterSplitter.split(document([paragraph]))
        #expect(result.chapters.count >= 9)
        #expect(result.chapters.allSatisfy { $0.text.utf16.count <= 6_000 })
        #expect(result.chapters.dropLast().allSatisfy { ["。", ".", "!", "?", "！", "？"].contains($0.text.last.map(String.init) ?? "") })
        // English sentences are joined by a space, which the cut drops.
        let joined = result.chapters.map(\.text).joined()
        #expect(joined.replacingOccurrences(of: " ", with: "") == paragraph.replacingOccurrences(of: " ", with: ""))
        #expect(result.chapters.allSatisfy { TextNormalizer.isNormalized($0.text) })
    }

    /// A part under a quarter of the split length takes the next paragraph whatever its
    /// length, as DOCX's do: a heading never stands alone as a part, before a paragraph
    /// longer than a part or before the first piece of one longer than a chapter.
    @Test func aHeadingNeverStandsAloneAsAPart() {
        let settings = ChapterSplitter.Settings(rules: ChapterRule.defaults, splitLength: 100, maxChapterLength: 400)
        let paragraph = String(repeating: "字", count: 30)
        let long = String(repeating: "长", count: 350)
        let result = ChapterSplitter.split(document(["第一章 开始", long, paragraph, paragraph]), settings: settings)
        #expect(result.chapters.map { $0.text.utf16.count } == [357, 61])
        let longer = String(repeating: "长", count: 450)
        let cut = ChapterSplitter.split(document(["第一章 开始", longer, paragraph]), settings: settings)
        #expect(cut.chapters.first?.text.hasPrefix("第一章 开始\n长") == true)
        #expect(!cut.chapters.contains { $0.text == "第一章 开始" })
    }

    @Test func aRepeatedHeadingStaysText() {
        let paragraphs = ["第一章 风起", "第一章 风起", "夜色深沉。", "第二章 远行", "第二天清晨。"]
        let result = ChapterSplitter.split(document(paragraphs))
        #expect(result.chapters.map(\.text) == ["第一章 风起\n第一章 风起\n夜色深沉。", "第二章 远行\n第二天清晨。"])
    }

    @Test func volumesNestChapters() {
        let paragraphs = ["第一卷 黄雀", "第一章 开始", "正文。", "第二章 继续", "正文。", "第二卷 螳螂", "第三章 结束", "正文。"]
        let result = ChapterSplitter.split(document(paragraphs))
        #expect(result.toc.map(\.title) == ["第一卷 黄雀", "第一章 开始", "第二章 继续", "第二卷 螳螂", "第三章 结束"])
        #expect(result.toc.map(\.level) == [0, 1, 1, 0, 1])
        #expect(result.chapters[1].styleRuns.first?.kind == .heading(level: 2))
    }

    @Test func runsAttachmentsAndAnchorsFollowTheirText() {
        let doc = document(["Intro", "Chapter A", "Text of A.", "Chapter B", "Text of B."], headings: [1: 1, 3: 1]) { builder, ranges in
            // A color over everything, crossing both cuts; a size over a heading and its text.
            builder.addRun(.color(ReaderColor(hex: 0xFF0000)), range: 0..<ranges[4].upperBound)
            builder.addRun(.textScale(1.2), range: ranges[3].lowerBound..<ranges[4].upperBound)
            builder.addAnchor("end")
        }
        var withImage = doc
        // An attachment in chapter B ("Text of B." -> its "T" stands in for an image here).
        withImage.text = doc.text.replacingOccurrences(of: "Text of B.", with: "\u{FFFC}ext of B.")
        withImage.attachments = [ChapterContent.Attachment(utf16Offset: (withImage.text as NSString).range(of: "\u{FFFC}").location, resourceName: "x.png")]
        withImage.anchors["b"] = (doc.text as NSString).range(of: "Chapter B").location

        let result = ChapterSplitter.split(withImage)
        #expect(result.chapters.map(\.text) == ["Intro", "Chapter A\nText of A.", "Chapter B\n\u{FFFC}ext of B."])
        for chapter in result.chapters {
            #expect(chapter.styleRuns.contains { $0.kind == .color(ReaderColor(hex: 0xFF0000)) && $0.range == 0..<chapter.text.utf16.count })
        }
        let last = result.chapters[2]
        #expect(last.texts(of: .textScale(1.2)) == ["\u{FFFC}ext of B."])
        #expect(last.attachments == [ChapterContent.Attachment(utf16Offset: 10, resourceName: "x.png")])
        #expect(result.anchors["b"] == TextPosition(chapterIndex: 2, utf16Offset: 0))
        #expect(result.anchors["end"] == TextPosition(chapterIndex: 2, utf16Offset: last.text.utf16.count))
    }

    @Test func stackedHeadingsStartOneChapter() {
        let paragraphs = ["Front.", "Chapter 1", "Departure", "Text one.", "Chapter 2", "Chapter 2", "Text two.",
                          "Part Two", "Chapter 3", "The Sea", "Text three.", "Contents", "One", "Two", "Three", "Last text."]
        let headings = [1: 2, 2: 2, 4: 2, 5: 2, 7: 2, 8: 2, 9: 2, 11: 2, 12: 2, 13: 2, 14: 2]
        let result = ChapterSplitter.split(document(paragraphs, headings: headings))
        // Two (or three) headings in a row with text after them are one chapter's; a repeated
        // line is named once; more in a row are left as they are.
        #expect(result.toc.map(\.title) == [
            "", "Chapter 1 Departure", "Chapter 2", "Part Two Chapter 3 The Sea", "Contents", "One", "Two", "Three",
        ])
        #expect(result.chapters[1].text == "Chapter 1\nDeparture\nText one.")
        #expect(result.chapters[1].texts(of: .heading(level: 2)) == ["Chapter 1", "Departure"])
        #expect(result.chapters.map(\.text).joined(separator: "\n") == paragraphs.joined(separator: "\n"))
        // Headings of different levels are not joined.
        let levels = ChapterSplitter.split(document(["Chapter 1", "Text.", "Part Two", "Chapter 2", "Text."], headings: [0: 2, 2: 1, 3: 2]))
        #expect(levels.toc.map(\.title) == ["Chapter 1", "Part Two", "Chapter 2"])
    }

    @Test func aHeadingOnTwoLinesIsOneHeading() {
        let doc = document(["Chapter 1", "Departure", "Text one.", "Chapter 2", "Home", "Text two."]) { builder, ranges in
            builder.addRun(.heading(level: 2), range: ranges[0].lowerBound..<ranges[1].upperBound)
            builder.addRun(.heading(level: 2), range: ranges[3].lowerBound..<ranges[4].upperBound)
        }
        let result = ChapterSplitter.split(doc)
        #expect(result.toc.map(\.title) == ["Chapter 1 Departure", "Chapter 2 Home"])
        #expect(result.chapters.map(\.text) == ["Chapter 1\nDeparture\nText one.", "Chapter 2\nHome\nText two."])
    }

    @Test func theHeadingThatNamesTheBook() {
        func title(_ paragraphs: [String], _ headings: [Int: Int]) -> String? {
            ChapterSplitter.split(document(paragraphs, headings: headings)).title
        }
        // Above the chapters' level, before them.
        #expect(title(["The Long Road", "Chapter 1", "Text.", "Chapter 2", "Text."], [0: 1, 1: 2, 3: 2]) == "The Long Road")
        // Of the chapters' own level: a chapter's.
        #expect(title(["Chapter 1", "Text.", "Chapter 2", "Text."], [0: 1, 2: 1]) == nil)
        #expect(title(["第一章 风起", "正文。", "第二章 远行", "正文。"], [0: 2, 2: 2]) == nil)
        // Headings that never repeat: the highest, unless the chapter rules take it for a chapter's.
        #expect(title(["Notes", "Text."], [0: 1]) == "Notes")
        #expect(title(["Chapter 1", "Text."], [0: 1]) == nil)
        #expect(title(["Intro", "Text.", "Big", "Text."], [0: 2, 2: 1]) == nil)
        #expect(title(["Text only."], [:]) == nil)
    }

    @Test func emptyDocumentHasNoChapters() {
        let result = ChapterSplitter.split(RichDocument(text: ""))
        #expect(result.chapters.isEmpty && result.toc.isEmpty)
    }

    // MARK: Notes

    /// A document whose paragraphs refer to notes: "{n}" in a paragraph is a reference to
    /// note n, written as a converter writes it ("[n]", raised), and U+FFFC a picture.
    private func notedDocument(
        _ paragraphs: [String], headings: [Int: Int] = [:], notes: [Int: RichDocument]
    ) -> RichDocument {
        var builder = ChapterTextBuilder()
        var references = RichDocument.NoteReferences()
        var pictures = 0
        func append(_ text: Substring) {
            for (position, part) in text.split(separator: "\u{FFFC}", omittingEmptySubsequences: false).enumerated() {
                if position > 0 {
                    builder.appendAttachment(resourceName: "image-\(pictures).png")
                    pictures += 1
                }
                builder.append(String(part))
            }
        }
        for (index, paragraph) in paragraphs.enumerated() {
            let start = builder.rawLength
            for (position, piece) in paragraph.split(separator: "{", omittingEmptySubsequences: false).enumerated() {
                guard position > 0, let close = piece.firstIndex(of: "}"), let number = Int(piece[..<close]) else {
                    append(piece)
                    continue
                }
                builder.addRun(.superscript, range: references.append(number, to: &builder))
                append(piece[piece.index(after: close)...])
            }
            if let level = headings[index] { builder.addRun(.heading(level: level), from: start) }
            builder.breakParagraph()
        }
        return references.document(builder.finish(), bodies: notes)
    }

    private func notes(_ texts: [Int: String]) -> [Int: RichDocument] {
        texts.mapValues { RichDocument(text: $0) }
    }

    @Test func notesFollowTheLastPartOfTheChapterThatFirstRefersToThem() {
        let long = body(30_000, seed: 3)
        let paragraphs = ["Chapter 1", "It starts here{1}."] + long + ["Chapter 2", "Again{1}, and new{2}.", "The end."]
        let headings = [0: 2, paragraphs.count - 3: 2]
        let document = notedDocument(paragraphs, headings: headings, notes: notes([1: "Note one.", 2: "Note two."]))
        let result = ChapterSplitter.split(document)

        // The parts are cut as without notes; the notes follow the last part of their chapter.
        var plain = document
        plain.notes = []
        let without = ChapterSplitter.split(plain)
        #expect(result.chapters.count == without.chapters.count)
        #expect(result.toc == without.toc)
        let last = result.chapters.count - 1
        let partsOfOne = result.chapters.indices.filter { $0 < last }
        #expect(partsOfOne.count >= 4)
        for index in partsOfOne.dropLast() { #expect(result.chapters[index].text == without.chapters[index].text) }
        let endOfOne = result.chapters[last - 1]
        #expect(endOfOne.text == without.chapters[last - 1].text + "\n———\n[1] Note one.")
        #expect(endOfOne.texts(of: .textScale(ChapterContent.notesScale)) == ["———\n[1] Note one."])
        #expect(endOfOne.texts(of: .noIndent) == ["———\n[1] Note one."])
        #expect(endOfOne.texts(of: .superscript) == ["[1]"])
        #expect(result.chapters[0].texts(of: .superscript) == ["[1]"])
        // A note referred to again is written once, where it was first referred to.
        #expect(result.chapters[last].text == "Chapter 2\nAgain[1], and new[2].\nThe end.\n———\n[2] Note two.")
        #expect(result.chapters[last].texts(of: .superscript) == ["[1]", "[2]", "[2]"])
    }

    @Test func titlesLeaveReferencesOut() {
        let document = notedDocument(
            ["The Book{1}", "Chapter 1{2}", "Text.", "Chapter 2", "Text{3}."], headings: [0: 1, 1: 2, 3: 2],
            notes: notes([1: "On the title.", 2: "On chapter one.", 3: "In the text."]))
        let result = ChapterSplitter.split(document)
        #expect(result.title == "The Book")
        #expect(result.toc.map(\.title) == ["", "Chapter 1", "Chapter 2"])
        #expect(result.chapters.map(\.title) == ["", "Chapter 1", "Chapter 2"])
        #expect(result.chapters[0].text == "The Book[1]\n———\n[1] On the title.")
        #expect(result.chapters[1].text == "Chapter 1[2]\nText.\n———\n[2] On chapter one.")
        // Rule-found headings too: a reference does not hide "Chapter 3" from the rules.
        let ruled = ChapterSplitter.split(notedDocument(
            ["Chapter 1{1}", "Text.", "Chapter 2", "Text."], notes: notes([1: "A note."])))
        #expect(ruled.toc.map(\.title) == ["Chapter 1", "Chapter 2"])
    }

    @Test func notesLongerThanAChapterAreCutIntoPartsOfTheirOwn() {
        let note = body(1_000, seed: 5).joined(separator: " ")
        let references = (1...30).map { "Paragraph \($0) refers{\($0)}." }
        let texts = Dictionary(uniqueKeysWithValues: (1...30).map { ($0, "\($0): " + note) })
        for headings in [[:], [0: 1]] {
            let result = ChapterSplitter.split(notedDocument(
                (headings.isEmpty ? [] : ["Chapter 1"]) + references, headings: headings, notes: notes(texts)))
            #expect(result.chapters.count >= 5)
            #expect(result.chapters[0].text.hasPrefix(headings.isEmpty ? "Paragraph 1 refers[1]." : "Chapter 1\n"))
            #expect(!result.chapters[0].text.contains("———"))
            #expect(result.chapters[1].text.hasPrefix("———\n[1] 1: "))
            for chapter in result.chapters.dropFirst() {
                #expect(chapter.text.utf16.count <= 6_000)
                #expect(chapter.texts(of: .textScale(ChapterContent.notesScale)) == [chapter.text])
                #expect(chapter.title == (headings.isEmpty ? "" : "Chapter 1"))
            }
            // Every note once, in order.
            let notesText = result.chapters.dropFirst().map(\.text).joined(separator: "\n")
            let labels = notesText.split(separator: "\n").filter { $0.hasPrefix("[") }.map { $0.prefix { $0 != " " } }
            #expect(labels == (1...30).map { "[\($0)]" })
            // The note parts run on from the chapter: under a title they have no entries, under
            // untitled text an untitled one each.
            let continuations = TXTBook.continuations(chapterCount: result.chapters.count, toc: result.toc)
            #expect(continuations == [false] + Array(repeating: true, count: result.chapters.count - 1))
            #expect(result.toc.count == (headings.isEmpty ? result.chapters.count : 1))
        }
    }

    @Test func theRuleNeverMakesAPartOfItsOwn() {
        // A first note longer than a chapter, and one just too long to share a part with
        // the rule: the rule stays with the first note's start.
        let words = body(30_000, seed: 9).joined(separator: " ")
        for (firstLength, others) in [(25_000, 0), (5_996, 4)] {
            let first = String(words.prefix(firstLength))
            #expect(first.utf16.count == firstLength)
            let texts = Dictionary(uniqueKeysWithValues: [(1, first)] + (0..<others).map { ($0 + 2, String(words.prefix(5_000))) })
            for headings in [[:], [0: 1]] {
                let references = (1...(others + 1)).map { "Paragraph \($0) refers{\($0)}." }
                let result = ChapterSplitter.split(notedDocument(
                    (headings.isEmpty ? [] : ["Chapter 1"]) + references, headings: headings, notes: notes(texts)))
                #expect(result.chapters.count >= 3)
                #expect(!result.chapters.contains { $0.text == ChapterContent.notesSeparator })
                #expect(result.chapters[1].text.hasPrefix("———\n[1] "))
                #expect(result.chapters[1].text.utf16.count <= 6_004)
                #expect(result.toc.count == (headings.isEmpty ? result.chapters.count : 1))
                let notesText = result.chapters.dropFirst().map(\.text).joined(separator: "\n")
                #expect(notesText.split(separator: "\n").filter { $0.hasPrefix("[") }.count == others + 1)
            }
        }
    }

    @Test func aNoteKeepsItsRunsAndPicturesButNotHeadingsOrSizes() {
        var noteBuilder = ChapterTextBuilder()
        noteBuilder.append("Title in a note")
        noteBuilder.addRun(.heading(level: 1), from: 0)
        noteBuilder.breakParagraph()
        let start = noteBuilder.rawLength
        noteBuilder.append("See ")
        noteBuilder.appendAttachment(resourceName: "image-1.png", altText: "a map")
        noteBuilder.append(" and big words")
        noteBuilder.addRun(.emphasis, range: start..<(start + 3))
        noteBuilder.addRun(.textScale(1.4), from: start)
        let body = RichDocument(noteBuilder.finish())

        var document = notedDocument(["Text{1} with a picture \u{FFFC} of its own."], notes: [1: body, 2: RichDocument(text: "Unused.")])
        #expect(document.notes.map(\.number) == [1])
        document.notes.append(RichDocument.Note(number: 2, references: [], body: RichDocument(text: "Unused.")))
        let result = ChapterSplitter.split(document)
        #expect(result.chapters.count == 1)
        let chapter = result.chapters[0]
        #expect(chapter.text == "Text[1] with a picture \u{FFFC} of its own.\n———\n[1] Title in a note\nSee \u{FFFC} and big words")
        #expect(chapter.attachments.map(\.resourceName) == ["image-0.png", "image-1.png"])
        #expect(chapter.attachments.last?.altText == "a map")
        let units = Array(chapter.text.utf16)
        #expect(chapter.attachments.allSatisfy { units[$0.utf16Offset] == 0xFFFC })
        #expect(chapter.texts(of: .emphasis) == ["See"])
        #expect(!chapter.styleRuns.contains { if case .heading = $0.kind { true } else { false } })
        #expect(!chapter.styleRuns.contains { $0.kind == .textScale(1.4) })
    }
}
