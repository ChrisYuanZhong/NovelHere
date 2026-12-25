import Foundation
import CoreModel
import ListeningContracts
import PDFImport

/// A private working copy outlives the file picker's permission and the Inbox copy.
/// Persist relative names only, since the sandbox can move between launches.
public struct ScanImport: Sendable, Identifiable {
    private struct Manifest: Codable, Sendable {
        let fileName: String
        let hash: String
        let textlessPages: IndexSet?
        var language: String?
        var nativeOnly: Bool?
        var pageCount: Int?
    }

    private let directory: URL
    private var manifest: Manifest
    public var id: URL { directory }
    public var fileName: String { manifest.fileName }
    public var nativeOnly: Bool { manifest.nativeOnly == true }
    public var hasNativeText: Bool {
        guard let count = manifest.pageCount, let pages = manifest.textlessPages else { return false }
        return pages.count < count
    }
    public var source: URL { directory.appendingPathComponent("original").appendingPathComponent(fileName) }
    private var receipt: URL { directory.appendingPathComponent("confirmed.json") }

    @concurrent
    public static func prepare(from url: URL, in root: URL, textlessPages: IndexSet? = nil) async throws -> Self {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            let folder = directory.appendingPathComponent("original", isDirectory: true)
            try LibraryFiles.createDirectory(folder)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var jobDirectory = directory
            try jobDirectory.setResourceValues(values)
            let copy = folder.appendingPathComponent(url.lastPathComponent)
            try LibraryFiles.copy(url.resolvingSymlinksInPath(), to: copy)
            let facts = try SourceInspection.inspect(copy, limits: BookImportOptions())
            guard facts.format == .pdf else { throw BookImportFailure.unsupportedFormat }
            let pageCount = try PDFBook(url: copy).pageCount
            return Self(directory: directory, manifest: Manifest(
                fileName: copy.lastPathComponent, hash: facts.sha256, textlessPages: textlessPages, pageCount: pageCount))
        } catch {
            LibraryFiles.remove(directory)
            throw error
        }
    }

    /// Only confirmed jobs restart. A preview abandoned by process termination is disposable.
    public static func recover(in root: URL) -> [Self] {
        LibraryFiles.subdirectories(of: root).compactMap { name in
            guard UUID(uuidString: name) != nil else { return nil }
            let directory = root.appendingPathComponent(name, isDirectory: true)
            let receipt = directory.appendingPathComponent("confirmed.json")
            guard FileManager.default.fileExists(atPath: receipt.path) else {
                LibraryFiles.remove(directory)
                return nil
            }
            guard let data = try? Data(contentsOf: receipt),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
                  BookFiles.isPlainName(manifest.fileName) else { return nil }
            return Self(directory: directory, manifest: manifest)
        }
    }

    public func confirmed(language: String?, nativeOnly: Bool = false) throws -> Self {
        var job = self
        job.manifest.language = language
        job.manifest.nativeOnly = nativeOnly && hasNativeText
        try JSONEncoder().encode(job.manifest).write(to: receipt, options: .atomic)
        return job
    }

    /// Revoke restart immediately, even if a Vision request is still draining.
    public func forgetConfirmation() { LibraryFiles.remove(receipt) }

    @concurrent
    public func discard() async {
        forgetConfirmation()
        LibraryFiles.remove(directory)
    }

    private func settings(language: String?, progress: @escaping @Sendable (Int, Int) -> Void) -> PDFOCRSettings {
        // Bump for changes to rendering/recognition. Encode the language as a single path component.
        let key = language.map { $0.utf8.map { String(format: "%02x", $0) }.joined() } ?? "auto"
        return PDFOCRSettings(directory: directory.appendingPathComponent("v\(PDFOCRSettings.configurationVersion)-" + key, isDirectory: true),
                              language: language, textlessPages: manifest.textlessPages, progress: progress)
    }

    public func preview(language: String?, pageIndex: Int?) throws -> PDFOCRPreview {
        try Task.checkCancellation()
        return try PDFBook.preview(url: source, ocr: settings(language: language) { _, _ in }, pageIndex: pageIndex)
    }

    public var options: BookImportOptions {
        var options = BookImportOptions()
        options.scan = self
        return options
    }

    func validatedSettings(hash: String, progress: @escaping @Sendable (ImportProgress) -> Void)
        throws(BookImportFailure) -> PDFOCRSettings? {
        guard hash == manifest.hash else { throw .corrupt }
        if nativeOnly { return nil }
        return settings(language: manifest.language) { done, total in
            progress(ImportProgress(stage: .recognizing(completed: done, total: total)))
        }
    }
}

extension BookLibrary {
    public nonisolated func usedRecognition(for book: BookRecord) -> Bool {
        guard book.format == .pdf, BookFiles.isPlainName(book.id) else { return false }
        return FileManager.default.fileExists(atPath: BookFiles.recognitionMarker(in: layout.directory(ofBook: book.id)).path)
    }
}

extension BookLibrary {
    static func hasOptionalFormatting(_ runs: [ChapterContent.StyleRun]) -> Bool {
        runs.contains { run in
            switch run.kind {
            case .heading, .emphasis, .strong: false
            default: true
            }
        }
    }

    /// A mixed PDF may still contain original styling on its native pages.
    public func offersBookFormatting(for book: BookRecord) async -> Bool {
        guard usedRecognition(for: book) else { return true }
        let marker = BookFiles.recognitionMarker(in: layout.directory(ofBook: book.id))
        switch try? String(contentsOf: marker, encoding: .utf8) {
        case "Vision OCR (plain)": return false
        case "Vision OCR (formatted)": return true
        default: break
        }
        // Older scans only recorded that recognition ran. Read the stored style
        // metadata without opening the source PDF or repeating recognition.
        for index in 0..<book.chapterCount {
            guard !Task.isCancelled, let row = try? catalog.chapter(bookID: book.id, index: index) else { return true }
            if Self.hasOptionalFormatting(row.styleRuns) { return true }
            await Task.yield()
        }
        return false
    }
}
