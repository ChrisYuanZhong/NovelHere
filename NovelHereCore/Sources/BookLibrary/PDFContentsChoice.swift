import CoreModel
import Foundation
import ListeningContracts
import PDFImport

public enum PDFContentsPreference {
    public static func key(_ bookID: String) -> String { "pdfAutomaticContents." + bookID }
}

extension BookLibrary {
    @concurrent
    public nonisolated func hasPDFBookmarks(_ book: BookRecord) async -> Bool {
        guard book.format == .pdf, let url = sourceFileURL(of: book) else { return false }
        let marker = url.deletingLastPathComponent().appendingPathComponent("pdf-contents-mode")
        if let mode = try? String(contentsOf: marker, encoding: .utf8) { return mode == "embedded" }
        return PDFBook.matchesBookmarks(at: url, stored: book.toc)
    }

    /// Used by all navigation surfaces after the reader opts in.
    public func automaticContents(for book: BookRecord) async throws -> [TOCEntry] {
        guard book.format == .pdf else { return book.toc }
        if let entries = detectedPDFContents.value(for: book.id) { return entries }
        var entries: [TOCEntry] = []
        for index in 0..<book.chapterCount {
            try Task.checkCancellation()
            let text = try storedContent(bookID: book.id, index: index).text
            entries += PDFBook.detectedEntries(in: text, chapterIndex: index)
            await Task.yield()
        }
        try Task.checkCancellation()
        guard try catalog.book(id: book.id) == book else { return book.toc }
        let result = entries.isEmpty ? book.toc : entries
        detectedPDFContents.insert(result, for: book.id, cost: 1)
        return result
    }
}
