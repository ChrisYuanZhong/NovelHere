import CoreModel
import Foundation
import Testing
@testable import DOCXImport

/// Chapters of documents that are not built on Heading 1.
@Suite struct DOCXChapterTests {
    @Test func topMostOutlineLevelPresentStartsChapters() throws {
        var builder = DOCXBuilder(body: [
            para("Opening words."),
            para("Part A", style: "Heading2"), para("One."),
            para("Section", style: "berschrift3"), para("Two."),
            para("Part B", style: "Heading2"), para("Three."),
        ].joined())
        builder.styles = SampleDocument.styles
        let book = try builder.open()
        #expect(book.chapterCount == 3)
        #expect(try book.chapter(at: 0).text == "Opening words.")
        #expect(try book.chapter(at: 1).texts(of: .heading(level: 2)) == ["Part A"])
        #expect(try book.chapter(at: 1).texts(of: .heading(level: 3)) == ["Section"])
        let section = try #require(try book.chapter(at: 1).text.utf16Range(of: "Section")).lowerBound
        #expect(book.toc == [
            TOCEntry(title: "", level: 0, chapterIndex: 0),
            TOCEntry(title: "Part A", level: 0, chapterIndex: 1),
            TOCEntry(title: "Section", level: 1, chapterIndex: 1, utf16Offset: section),
            TOCEntry(title: "Part B", level: 0, chapterIndex: 2),
        ])
    }

    @Test func singleTopHeadingTakesTheNextLevelAlong() throws {
        var builder = DOCXBuilder(body: [
            para("The Harbor Road", style: "Heading1"), para("A novel."),
            para("Chapter One", style: "Heading2"), para("One."),
            para("Evening", style: "berschrift3"), para("Two."),
            para("Chapter Two", style: "Heading2"), para("Three."),
        ].joined())
        builder.styles = SampleDocument.styles
        let book = try builder.open()
        #expect(book.chapterCount == 3)
        #expect(book.toc.map(\.title) == ["The Harbor Road", "Chapter One", "Evening", "Chapter Two"])
        #expect(book.toc.map(\.level) == [0, 0, 1, 0])
        #expect(try book.chapter(at: 0).isFrontMatter)
        #expect(try book.chapter(at: 1).texts(of: .heading(level: 2)) == ["Chapter One"])
    }

    @Test func repeatedTopHeadingsAreTheChapters() throws {
        var builder = DOCXBuilder(body: [
            para("Part One", style: "Heading1"), para("Chapter One", style: "Heading2"), para("One."),
            para("Chapter Two", style: "Heading2"), para("Two."),
            para("Part Two", style: "Heading1"), para("Chapter Three", style: "Heading2"), para("Three."),
        ].joined())
        builder.styles = SampleDocument.styles
        let book = try builder.open()
        #expect(book.chapterCount == 2)
        #expect(book.toc.map(\.title) == ["Part One", "Chapter One", "Chapter Two", "Part Two", "Chapter Three"])
        #expect(book.toc.map(\.level) == [0, 1, 1, 0, 1])
        #expect(book.toc.map(\.chapterIndex) == [0, 0, 0, 1, 1])
    }

    @Test func headingCutByLineBreaksIsOneTitle() throws {
        var builder = DOCXBuilder(body: p(r("Chapter One") + "<w:r><w:br/></w:r>" + r("The Pier"), style: "Heading1")
            + para("Text."))
        builder.styles = SampleDocument.styles
        let book = try builder.open()
        #expect(book.toc.map(\.title) == ["Chapter One The Pier"])
        let chapter = try book.chapter(at: 0)
        #expect(chapter.title == "Chapter One The Pier")
        #expect(chapter.texts(of: .heading(level: 1)) == ["Chapter One", "The Pier"])
    }

    @Test func documentWithoutHeadingStylesUsesTheTXTRules() throws {
        let body = [
            para("The Harbor Road"), para("By Anna Rowe"),
            para("Chapter 1"), para("The boat came in at dawn."),
            para("Chapter 2: The Steps"), para("She carried a case."),
            para("第三章 归乡"), para("天还没有亮。"),
        ].joined()
        let book = try DOCXBuilder(body: body).open()
        #expect(book.toc.map(\.title) == ["", "Chapter 1", "Chapter 2: The Steps", "第三章 归乡"])
        #expect(book.chapterCount == 4)
        #expect(try book.chapter(at: 0).isFrontMatter)
        let two = try book.chapter(at: 2)
        #expect(two.text == "Chapter 2: The Steps\nShe carried a case.")
        #expect(two.texts(of: .heading(level: 1)) == ["Chapter 2: The Steps"])
    }

    @Test func softReturnLinesAreMatchedOneByOne() throws {
        let lines = ["Chapter 1", "The boat came in.", "Chapter 2", "The case was heavy."]
        let body = p(lines.map { r($0) }.joined(separator: "<w:r><w:br/></w:r>"))
        let book = try DOCXBuilder(body: body).open()
        #expect(book.toc.map(\.title) == ["Chapter 1", "Chapter 2"])
        #expect(try book.chapter(at: 1).text == "Chapter 2\nThe case was heavy.")
    }

    @Test func volumesNestTheirChapters() throws {
        let body = [
            para("第一卷 山路"), para("第一章 归乡"), para("正文一。"), para("第二章 旧屋"), para("正文二。"),
            para("第二卷 远行"), para("第三章 上船"), para("正文三。"),
        ].joined()
        let book = try DOCXBuilder(body: body).open()
        #expect(book.toc.map(\.title) == ["第一卷 山路", "第一章 归乡", "第二章 旧屋", "第二卷 远行", "第三章 上船"])
        #expect(book.toc.map(\.level) == [0, 1, 1, 0, 1])
        #expect(try book.chapter(at: 1).texts(of: .heading(level: 2)) == ["第一章 归乡"])
    }

    @Test func typedContentsListIsFoldedIntoTheFrontMatter() throws {
        let body = [
            para("Contents"), para("Chapter 1"), para("Chapter 2"), para("Chapter 3"),
            para("Chapter 1"), para("Text one."), para("Chapter 2"), para("Text two."), para("Chapter 3"), para("Text three."),
        ].joined()
        let book = try DOCXBuilder(body: body).open()
        #expect(book.chapterCount == 4)
        let front = try book.chapter(at: 0)
        #expect(front.text == "Contents\nChapter 1\nChapter 2\nChapter 3")
        #expect(front.isFrontMatter)
        #expect(front.styleRuns.isEmpty)
        #expect(book.toc.map(\.title) == ["Chapter 1", "Chapter 2", "Chapter 3"])
        #expect(book.toc.map(\.chapterIndex) == [1, 2, 3])
    }

    @Test func headingPrintedTwiceStaysInItsChapter() throws {
        let body = [para("Chapter 1"), para("Chapter 1"), para("Text."), para("Chapter 2"), para("More.")].joined()
        let book = try DOCXBuilder(body: body).open()
        #expect(book.toc.map(\.title) == ["Chapter 1", "Chapter 2"])
        #expect(try book.chapter(at: 0).text == "Chapter 1\nChapter 1\nText.")
    }

    @Test func longTextWithoutHeadingsIsCutIntoParts() throws {
        let sentence = "The tide came in and went out again while the town slept. "
        let paragraph = String(repeating: sentence, count: 10)   // about 590 characters
        let body = String(repeating: para(paragraph), count: 60)   // about 35,000 characters
        let book = try DOCXBuilder(body: body).open()
        #expect(book.chapterCount > 4)
        #expect(book.toc.count == book.chapterCount)
        #expect(book.toc.allSatisfy { $0.title.isEmpty && $0.level == 0 })
        for index in 0..<book.chapterCount {
            let chapter = try book.chapter(at: index)
            #expect(chapter.text.utf16.count <= 6_000 + 6_000 / 4 + paragraph.utf16.count)
            #expect(!chapter.isFrontMatter)
        }
    }

    @Test func shortTextWithoutHeadingsIsOneChapter() throws {
        let book = try DOCXBuilder(body: para("Only a note.") + para("Two lines.")).open()
        #expect(book.chapterCount == 1)
        #expect(book.toc == [TOCEntry(title: "", level: 0, chapterIndex: 0)])
        #expect(try !book.chapter(at: 0).isFrontMatter)
    }

    static let longParagraph = String(
        repeating: "The tide came in and went out again while the town slept. ", count: 10)   // about 590 characters

    /// Chapters typed as plain paragraphs, each with five long paragraphs under it.
    static func typedChapters(_ count: Int) -> String {
        (1...count).map { para("Chapter \($0)") + String(repeating: para(longParagraph), count: 5) }.joined()
    }

    @Test func titleInHeadingStyleAboveTypedChapters() throws {
        // A manuscript with only its title in Heading 1: the typed chapter headings are the
        // chapters, as with no heading styles at all.
        var builder = DOCXBuilder(body: para("The Harbor Road", style: "Heading1") + para("By Anna Rowe") + Self.typedChapters(20))
        builder.styles = SampleDocument.styles
        let book = try builder.open()
        #expect(book.chapterCount == 21)
        #expect(book.toc.map(\.title) == ["The Harbor Road"] + (1...20).map { "Chapter \($0)" })
        #expect(book.toc.allSatisfy { $0.level == 0 })
        let front = try book.chapter(at: 0)
        #expect(front.paragraphs == ["The Harbor Road", "By Anna Rowe"])
        #expect(front.isFrontMatter)
        let one = try book.chapter(at: 1)
        #expect(one.title == "Chapter 1")
        #expect(one.texts(of: .heading(level: 1)) == ["Chapter 1"])
        #expect(!one.isFrontMatter)
    }

    @Test func headingStyleOnlyAtTheEndLeavesTypedChaptersFound() throws {
        var builder = DOCXBuilder(body: Self.typedChapters(6) + para("About the Author", style: "Heading1") + para("She lives by the sea."))
        builder.styles = SampleDocument.styles
        let book = try builder.open()
        #expect(book.toc.map(\.title) == (1...6).map { "Chapter \($0)" } + ["About the Author"])
        #expect(book.chapterCount == 7)
    }

    @Test func typedChaptersInsideHeadingStyleParts() throws {
        // Each part is longer than one chapter could be (about 24,000 characters).
        var builder = DOCXBuilder(body: para("Part One", style: "Heading1") + Self.typedChapters(8)
            + para("Part Two", style: "Heading1") + Self.typedChapters(8))
        builder.styles = SampleDocument.styles
        let book = try builder.open()
        let titles = ["Part One"] + (1...8).map { "Chapter \($0)" } + ["Part Two"] + (1...8).map { "Chapter \($0)" }
        #expect(book.toc.map(\.title) == titles)
        #expect(book.toc.map(\.level) == [0] + Array(repeating: 1, count: 8) + [0] + Array(repeating: 1, count: 8))
        #expect(book.chapterCount == 18)
        let part = try book.chapter(at: 0)
        #expect(part.text == "Part One")
        #expect(!part.isFrontMatter)
        #expect(try book.chapter(at: 1).texts(of: .heading(level: 2)) == ["Chapter 1"])
    }

    @Test func oneTypedHeadingInsideAHeadingStyleChapterIsText() throws {
        // A long chapter under Heading 1 that quotes a line looking like a heading starts no
        // chapter there: it is only cut into parts, as every chapter too long for one is.
        let chapter = String(repeating: para(Self.longParagraph), count: 40) + para("Chapter 12") + para(Self.longParagraph)
        var builder = DOCXBuilder(body: para("One", style: "Heading1") + chapter + para("Two", style: "Heading1") + chapter)
        builder.styles = SampleDocument.styles
        let book = try builder.open()
        #expect(book.toc.map(\.title) == ["One", "Two"])
        let titles = try (0..<book.chapterCount).map { try book.chapter(at: $0).title }
        #expect(Set(titles) == ["One", "Two"])
        for index in 0..<book.chapterCount {
            let headings = try book.chapter(at: index).styleRuns.filter { if case .heading = $0.kind { true } else { false } }
            #expect(headings.allSatisfy { $0.range.lowerBound == 0 })
        }
    }

    @Test func titlePageInTitleStyleBeforeRuleChapters() throws {
        var builder = DOCXBuilder(body: [
            para("The Harbor Road", style: "Title"), para("Second title line", style: "Title"), para("By Anna Rowe"),
            para("Chapter 1"), para("Text one."), para("Chapter 2"), para("Text two."),
        ].joined())
        builder.styles = SampleDocument.styles
        let book = try builder.open()
        #expect(book.toc.map(\.title) == ["The Harbor Road", "Chapter 1", "Chapter 2"])
        let front = try book.chapter(at: 0)
        #expect(front.text == "The Harbor Road\nSecond title line\nBy Anna Rowe")
        #expect(front.isFrontMatter)
        #expect(front.texts(of: .heading(level: 1)) == ["The Harbor Road", "Second title line"])
    }
}
