import ListeningShared
import CoreModel
import PDFKit
import Testing
@testable import BookLibrary

struct PDFContentsChoiceTests {
    @Test func bookmarksAndDetectedTitlesUseTheSameStoredText() async throws {
        let fixture = try LibraryFixture()
        let bytes = try SimplePDF.text(pages: [
            ["Chapter 1", "", "The water was calm."], ["Chapter 2", "", "The tide was rising."]
        ])
        let source = try #require(PDFDocument(data: bytes))
        let pdf = PDFDocument()
        for index in 0..<source.pageCount {
            pdf.insert(try #require(source.page(at: index)?.copy() as? PDFPage), at: index)
        }
        let root = PDFOutline()
        for i in 0..<2 {
            let entry = PDFOutline()
            entry.label = "Bookmark \(i + 1)"
            entry.destination = PDFDestination(page: try #require(pdf.page(at: i)), at: CGPoint(x: 0, y: 600))
            root.insertChild(entry, at: i)
        }
        pdf.outlineRoot = root
        let url = try fixture.write(try #require(pdf.dataRepresentation()), named: "Tide.pdf")
        let book = try await fixture.library.importBook(from: url).book
        #expect(book.toc.map(\.title) == ["Bookmark 1", "Bookmark 2"])
        let library = fixture.relaunched()
        #expect(await library.hasPDFBookmarks(book))
        let before = try await library.storedContent(bookID: book.id, index: 1)
        let entries = try await library.automaticContents(for: book)
        #expect(entries.map(\.title) == ["Chapter 1", "Chapter 2"])
        #expect(try await library.storedContent(bookID: book.id, index: 1) == before)
        let key = PDFContentsPreference.key(book.id)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        #expect(try await library.outline(bookID: book.id).pdfNavigation == nil)
        UserDefaults.standard.set(true, forKey: key)
        #expect(try await library.outline(bookID: book.id).toc == entries)
        #expect(try await fixture.relaunched().outline(bookID: book.id).pdfNavigation?.entries == entries)
        for try await hit in library.search(bookID: book.id, query: "water") {
            #expect(hit.chapterTitle == "Chapter 1")
        }
        UserDefaults.standard.set(false, forKey: key)
        #expect(try await library.outline(bookID: book.id).toc == book.toc)
        let copy = try #require(library.sourceFileURL(of: book))
        try FileManager.default.removeItem(at: copy.deletingLastPathComponent().appendingPathComponent("pdf-contents-mode"))
        #expect(await library.hasPDFBookmarks(book))
        let plain = try fixture.write(bytes, named: "Plain.pdf")
        let other = try await library.importBook(from: plain).book
        #expect(await !library.hasPDFBookmarks(other))
    }
}

extension PDFContentsChoiceTests {
    @Test func positionAndStepsIncludeSubsectionsAndRespectBookEdges() throws {
        let entries = [TOCEntry(title: "第3章 数据治理", chapterIndex: 2, utf16Offset: 8),
                       TOCEntry(title: "3.1 引言", level: 1, chapterIndex: 2, utf16Offset: 52),
                       TOCEntry(title: "第4章 数据架构", chapterIndex: 3)]
        let navigation = try #require(PDFNavigation(entries))
        let front = TextPosition(chapterIndex: 0)
        #expect(navigation.entry(at: front) == nil)
        #expect(navigation.entry(at: front, step: 1) == entries[0])
        let here = TextPosition(chapterIndex: 2, utf16Offset: 52)
        #expect(navigation.entry(at: here) == entries[1])
        #expect(navigation.entry(at: here, step: -1) == entries[0])
        #expect(navigation.entry(at: here, step: 1) == entries[2])
        #expect(navigation.entry(at: entries[2].position, step: 1) == nil)
        #expect(navigation.range(at: here, map: .identity(length: 80)) == 52..<80)
        #expect(navigation.range(at: entries[0].position, map: .identity(length: 80)) == 8..<52)
    }
}
