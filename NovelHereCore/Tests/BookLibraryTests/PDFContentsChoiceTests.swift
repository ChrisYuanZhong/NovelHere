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
        let copy = try #require(library.sourceFileURL(of: book))
        try FileManager.default.removeItem(at: copy.deletingLastPathComponent().appendingPathComponent("pdf-contents-mode"))
        #expect(await library.hasPDFBookmarks(book))
        let plain = try fixture.write(bytes, named: "Plain.pdf")
        let other = try await library.importBook(from: plain).book
        #expect(await !library.hasPDFBookmarks(other))
    }
}
