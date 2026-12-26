import CoreModel
import Foundation
import ListeningContracts
import PDFImport

public enum PDFContentsPreference {
    // Older links included running headers. Rebuild them from stored text
    // without changing reading offsets or the user's bookmark preference.
    static let automaticMode = "automatic-linked-v2"
    static let linkedFile = "pdf-linked-contents-v2"

    public static func key(_ bookID: String) -> String { "pdfAutomaticContents." + bookID }
}

extension BookLibrary {
    @concurrent
    private static func detect(_ stored: StoredPDFContents, onlyLinked: Bool) async throws -> [TOCEntry] {
        try stored.detected(onlyLinked: onlyLinked)
    }

    func needsLegacyLinking(_ book: BookRecord) -> Bool {
        guard let source = sourceFileURL(of: book) else { return false }
        let marker = source.deletingLastPathComponent().appendingPathComponent("pdf-contents-mode")
        return (try? String(contentsOf: marker, encoding: .utf8)) != PDFContentsPreference.automaticMode
    }

    @concurrent
    public nonisolated func hasPDFBookmarks(_ book: BookRecord) async -> Bool {
        guard book.format == .pdf, let url = sourceFileURL(of: book) else { return false }
        let marker = url.deletingLastPathComponent().appendingPathComponent("pdf-contents-mode")
        if let mode = try? String(contentsOf: marker, encoding: .utf8) { return mode == "embedded" }
        return PDFBook.matchesBookmarks(at: url, stored: book.toc)
    }

    /// Used by all navigation surfaces after the reader opts in.
    public func automaticContents(for book: BookRecord, onlyLinked: Bool = false) async throws -> [TOCEntry] {
        guard book.format == .pdf else { return book.toc }
        if let entries = detectedPDFContents.value(for: book.id) { return entries }
        if let source = sourceFileURL(of: book) {
            let url = source.deletingLastPathComponent().appendingPathComponent(PDFContentsPreference.linkedFile)
            if let data = try? Data(contentsOf: url), let links = try? JSONDecoder().decode([TOCEntry].self, from: data),
               !links.isEmpty {
                detectedPDFContents.insert(links, for: book.id, cost: 1)
                return links
            }
        }
        var stored = StoredPDFContents()
        for index in 0..<book.chapterCount {
            try Task.checkCancellation()
            let text = try storedContent(bookID: book.id, index: index).text
            stored.append(text)
            await Task.yield()
        }
        let entries = try await Self.detect(stored, onlyLinked: onlyLinked)
        try Task.checkCancellation()
        guard try catalog.book(id: book.id) == book else { return book.toc }
        let result = entries.isEmpty ? book.toc : entries
        detectedPDFContents.insert(result, for: book.id, cost: 1)
        return result
    }
}
