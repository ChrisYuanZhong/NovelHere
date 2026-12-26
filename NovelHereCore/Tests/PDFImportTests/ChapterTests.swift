import CoreGraphics
import CoreModel
import Foundation
import PDFKit
import Testing
@testable import PDFImport
import TXTImport

@Suite struct ChapterTests {
    /// The text a TOC entry points at, as far as `length` characters.
    static func text(at entry: TOCEntry, in book: PDFBook, length: Int) throws -> String {
        let text = try book.chapter(at: entry.chapterIndex).text as NSString
        guard entry.utf16Offset <= text.length else { return "" }
        return text.substring(with: NSRange(location: entry.utf16Offset, length: min(length, text.length - entry.utf16Offset)))
    }

    /// A title page, a preface and two chapters, the first with a section; bookmarks for
    /// all but the title page, written with PDFKit.
    static func outlinedBook() throws -> (data: Data, placements: [BookTypesetter.Placement]) {
        let writer = try PDFWriter(title: "The Lighthouse", author: "A. Keeper")
        var typesetter = BookTypesetter(writer: writer)
        typesetter.header = { $0 == 1 ? nil : ($0 % 2 == 0 ? "THE LIGHTHOUSE" : "A Made-Up Story") }
        typesetter.footer = { $0 == 1 ? nil : "\($0)" }
        typesetter.set([
            .heading("THE LIGHTHOUSE", size: 24),
            .line([Segment(text: "A Made-Up Story")], .centered),
            .pageBreak,
            .heading("Preface"),
            .paragraph(SampleText.english[0]),
            .pageBreak,
            .heading("The First Night"),
        ] + SampleText.english.map { .paragraph($0) } + [
            .heading("The Ledger", size: 14),
        ] + SampleText.english.prefix(4).map { .paragraph($0) } + [
            .heading("The Second Night"),
        ] + SampleText.english.suffix(3).map { .paragraph($0) })
        let placements = typesetter.placements
        let data = try PDFFixtures.addingOutline(to: writer.finish()) { document in
            func mark(_ title: String, _ heading: String, children: [PDFOutline] = []) -> PDFOutline {
                let placement = placements.first { $0.text == heading }
                return PDFFixtures.bookmark(
                    title, page: placement.flatMap { document.page(at: $0.page) }, top: placement.map { $0.top + 2 },
                    children: children)
            }
            return PDFFixtures.outline([
                mark("Preface", "Preface"),
                mark("1. The First Night", "The First Night", children: [mark("The Ledger", "The Ledger")]),
                mark("2. The Second Night", "The Second Night"),
            ])
        }
        return (data, placements)
    }

    @Test func outlineGivesChaptersAndEntries() throws {
        let (data, placements) = try Self.outlinedBook()
        // The section and the second chapter start partway down a page.
        let ledger = try #require(placements.first { $0.text == "The Ledger" })
        let second = try #require(placements.first { $0.text == "The Second Night" })
        #expect(ledger.top < 500 && second.top < 500)
        try PDFFixtures.withBook(data) { book in
            #expect(book.metadata.title == "The Lighthouse")
            #expect(book.metadata.author == "A. Keeper")
            #expect(book.chapterCount == 4)
            let chapters = try (0..<book.chapterCount).map { try book.chapter(at: $0) }
            #expect(chapters.map(\.title) == ["", "Preface", "1. The First Night", "2. The Second Night"])
            #expect(chapters[0].text == "THE LIGHTHOUSE\nA Made-Up Story")
            #expect(chapters[0].isFrontMatter)
            #expect(chapters[1].text == "Preface\n" + SampleText.english[0])
            #expect(chapters[2].text == (["The First Night"] + SampleText.english + ["The Ledger"] + SampleText.english.prefix(4)).joined(separator: "\n"))
            #expect(chapters[3].text == (["The Second Night"] + SampleText.english.suffix(3)).joined(separator: "\n"))
            #expect(chapters.dropFirst().allSatisfy { !$0.isFrontMatter })
            #expect(chapters[1].styleRuns.contains(.init(range: 0..<7, kind: .heading(level: 2))))
            #expect(chapters[0].styleRuns.contains(.init(range: 0..<14, kind: .heading(level: 1))))

            let toc = book.toc
            #expect(toc.map(\.title) == ["Preface", "1. The First Night", "The Ledger", "2. The Second Night"])
            #expect(toc.map(\.level) == [0, 0, 1, 0])
            #expect(toc.map(\.chapterIndex) == [1, 2, 2, 3])
            #expect(toc.map(\.utf16Offset)[0] == 0 && toc.map(\.utf16Offset)[1] == 0 && toc.map(\.utf16Offset)[3] == 0)
            let ledgerText = try Self.text(at: toc[2], in: book, length: 10)
            #expect(ledgerText == "The Ledger")
        }
    }

    /// An outline whose one top-level bookmark (the book's title) holds the chapters is read
    /// from the level below; a bookmark pointing at a page only points at its top.
    @Test func aSingleTopBookmarkIsReadFromTheLevelBelow() throws {
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        typesetter.header = { _ in nil }
        typesetter.set([.heading("Morning")] + SampleText.english.prefix(2).map { .paragraph($0) }
            + [.pageBreak, .heading("Evening")] + SampleText.english.suffix(2).map { .paragraph($0) })
        let data = try PDFFixtures.addingOutline(to: writer.finish()) { document in
            PDFFixtures.outline([
                PDFFixtures.bookmark("The Book", page: document.page(at: 0), top: nil, children: [
                    PDFFixtures.bookmark("Morning", page: document.page(at: 0), top: nil),
                    PDFFixtures.bookmark("Evening", page: document.page(at: 1), top: nil),
                ]),
            ])
        }
        try PDFFixtures.withBook(data) { book in
            #expect(book.chapterCount == 2)
            let evening = try book.chapter(at: 1).text
            #expect(evening.hasPrefix("Evening\n"))
            #expect(book.toc.map(\.title) == ["The Book", "Morning", "Evening"])
            #expect(book.toc.map(\.level) == [0, 0, 0])
            #expect(book.toc.map(\.chapterIndex) == [0, 0, 1])
        }
    }

    /// Without an outline, TXT's chapter rules find the chapters; a printed contents page
    /// (headings with nothing between them) is one named front-matter chapter.
    @Test func headingRulesWithoutAnOutline() throws {
        let titles = ["Chapter 1 The Harbor", "Chapter 2 The Ledger", "Chapter 3 The Storm"]
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        var blocks: [BookTypesetter.Block] = [.heading("Contents")]
        blocks += titles.map { .line([Segment(text: $0)], .flush) }
        for (index, title) in titles.enumerated() {
            blocks += [.pageBreak, .heading(title)]
            blocks += SampleText.english.dropFirst(index).prefix(3).map { .paragraph($0) }
        }
        typesetter.set(blocks)
        try PDFFixtures.withBook(writer.finish()) { book in
            #expect(book.chapterCount == 4)
            let chapters = try (0..<book.chapterCount).map { try book.chapter(at: $0) }
            #expect(chapters.map(\.title) == ["Contents"] + titles)
            #expect(chapters[0].text == (["Contents"] + titles).joined(separator: "\n"))
            #expect(chapters[0].isFrontMatter)
            #expect(chapters[2].text == ([titles[1]] + SampleText.english.dropFirst(1).prefix(3)).joined(separator: "\n"))
            #expect(chapters[2].styleRuns.contains { $0.range == 0..<titles[1].utf16.count && $0.kind == .heading(level: 1) })
            #expect(book.toc.map(\.title) == ["Contents"] + titles)
            #expect(book.toc.map(\.chapterIndex) == [0, 1, 2, 3])
            #expect(TXTBook.continuations(chapterCount: book.chapterCount, toc: book.toc) == [false, false, false, false])
        }
    }

    /// Headings in the body's size that open pages (no larger than the text, standing
    /// apart above it in the same place page after page) are chapters, not running heads.
    @Test func bodySizeHeadingsOpeningPagesAreChapters() throws {
        let titles = ["The Wind", "The Harbor", "The Ledger", "The Storm", "The Lamp", "The Gulls", "The Fog", "The Inspector", "The Orchard", "The Spring"]
        let headings = titles.enumerated().map { "Chapter \($0 + 1): \($1)" }
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        typesetter.header = { _ in nil }
        typesetter.set(headings.enumerated().flatMap { index, heading -> [BookTypesetter.Block] in
            (index > 0 ? [.pageBreak] : []) + [.line([Segment(text: heading, font: "Times-Bold")], .flush), .gap]
                + SampleText.english.dropFirst(index % 3).prefix(4).map { .paragraph($0) }
        })
        try PDFFixtures.withBook(writer.finish()) { book in
            #expect(book.chapterCount == headings.count)
            #expect(book.toc.map(\.title) == headings)
            let chapter = try book.chapter(at: 4)
            #expect(chapter.text == ([headings[4]] + SampleText.english.dropFirst(1).prefix(4)).joined(separator: "\n"))
        }
    }

    /// An outline that does not divide the text gives way to TXT's chapter rules: a lone
    /// "Cover" bookmark, or bookmarks for the front matter only.
    @Test func anOutlineThatDoesNotDivideTheTextGivesWay() throws {
        let titles = ["Chapter 1 The Harbor", "Chapter 2 The Ledger", "Chapter 3 The Storm"]
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        var blocks: [BookTypesetter.Block] = [.heading("THE LIGHTHOUSE", size: 24), .pageBreak, .heading("Contents")]
        blocks += titles.map { .line([Segment(text: $0)], .flush) }
        for title in titles {
            blocks += [.pageBreak, .heading(title)]
            blocks += SampleText.english.map { .paragraph($0) }
        }
        typesetter.set(blocks)
        let data = writer.finish()
        let cover = try PDFFixtures.addingOutline(to: data) { document in
            PDFFixtures.outline([PDFFixtures.bookmark("Cover", page: document.page(at: 0), top: nil)])
        }
        let frontMatter = try PDFFixtures.addingOutline(to: data) { document in
            PDFFixtures.outline([
                PDFFixtures.bookmark("Cover", page: document.page(at: 0), top: nil),
                PDFFixtures.bookmark("Contents", page: document.page(at: 1), top: nil),
            ])
        }
        for outlined in [cover, frontMatter] {
            try PDFFixtures.withBook(outlined) { book in
                #expect(book.chapterCount == 5)
                #expect(book.toc.map(\.title) == ["", "Contents"] + titles)
                let chapter = try book.chapter(at: 3)
                #expect(chapter.text == ([titles[1]] + SampleText.english).joined(separator: "\n"))
            }
        }
        // An outline that does divide it is kept, though the rules would find as much.
        let divided = try PDFFixtures.addingOutline(to: data) { document in
            PDFFixtures.outline([
                PDFFixtures.bookmark("Front", page: document.page(at: 0), top: nil),
                PDFFixtures.bookmark("One", page: document.page(at: 2), top: nil),
                PDFFixtures.bookmark("Two", page: document.page(at: 4), top: nil),
            ])
        }
        try PDFFixtures.withBook(divided) { book in
            #expect(book.toc.map(\.title) == ["Front", "One", "Two"])
        }
    }

    /// A book with neither outline nor headings is cut into untitled parts of about 6,000
    /// characters at paragraph ends, as a TXT book is.
    @Test func textWithoutHeadingsIsCutIntoParts() throws {
        let paragraphs = Array(repeating: SampleText.english, count: 16).flatMap { $0 }
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        typesetter.set(paragraphs.map { .paragraph($0) })
        try PDFFixtures.withBook(writer.finish()) { book in
            let total = paragraphs.joined(separator: "\n").utf16.count
            #expect(total > ChapterCut.maxChapterLength)
            #expect(book.chapterCount >= total / ChapterCut.splitLength)
            let chapters = try (0..<book.chapterCount).map { try book.chapter(at: $0) }
            #expect(chapters.map(\.text).joined(separator: "\n") == paragraphs.joined(separator: "\n"))
            #expect(chapters.allSatisfy { $0.title.isEmpty })
            // Whole paragraphs up to the part size; the last part may take a sliver.
            #expect(chapters.dropLast().allSatisfy { $0.text.utf16.count <= ChapterCut.splitLength })
            #expect(chapters.allSatisfy { $0.text.utf16.count >= ChapterCut.splitLength / 2 })
            #expect(book.toc.count == book.chapterCount)
            #expect(book.toc.allSatisfy { $0.title.isEmpty })
            #expect(TXTBook.continuations(chapterCount: book.chapterCount, toc: book.toc).dropFirst().allSatisfy { $0 })
        }
    }
}
