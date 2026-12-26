import CoreModel
import Foundation
import PDFImport
import ListeningContracts

/// Writes one book's directory under `importing/`: the source copy, `text.utf8` chapter by
/// chapter, the cover and the source hash, each synced. Used by `BookLibrary.importBook`
/// and `.reimport`, off the actor; the caller moves the directory into place and writes the
/// rows.
///
/// On any failure, and when the task is canceled between two chapters, the directory is
/// removed before the error is thrown.
struct BookStaging {
    struct Staged {
        let directory: URL
        let chapters: [ChapterRecord]
        let toc: [TOCEntry]
        /// What `LanguageDetection` reads for a book that declares no language.
        let languageSample: String
    }

    let layout: LibraryLayout
    let progress: @Sendable (ImportProgress) -> Void

    func stage(
        _ source: OpenedSource, bookID: String, copying sourceURL: URL, sourceHash: String
    ) throws(BookImportFailure) -> Staged {
        let directory = layout.newStagingDirectory()
        do throws(BookImportFailure) {
            try LibraryFiles.createDirectory(directory)
            let sourceCopy = directory.appendingPathComponent(BookFiles.sourceFileName(for: source.format.rawValue))
            try LibraryFiles.copy(sourceURL, to: sourceCopy)
            let (chapters, languageSample) = try writeText(
                of: source, bookID: bookID, to: BookFiles.textFile(in: directory))
            // EPUB: the anchors of the entries were found while the chapters were converted.
            let toc = source.book.toc
            progress(ImportProgress(stage: .writing, convertedChapters: chapters.count, chapterCount: chapters.count))
            try storeCover(of: source, in: directory)
            try LibraryFiles.write(Data(sourceHash.utf8), to: BookFiles.sourceHashFile(in: directory))
            if let pdf = source.book as? PDFBook {
                let mode = pdf.usesBookmarks ? "embedded" : PDFContentsPreference.automaticMode
                if let entries = pdf.linkedContents, let data = try? JSONEncoder().encode(entries) {
                    try LibraryFiles.write(data, to: directory.appendingPathComponent(PDFContentsPreference.linkedFile))
                }
                try LibraryFiles.write(Data(mode.utf8), to: directory.appendingPathComponent("pdf-contents-mode"))
            }
            if source.recognized {
                let formatted = chapters.contains { BookLibrary.hasOptionalFormatting($0.styleRuns) }
                let marker = formatted ? "Vision OCR (formatted)" : "Vision OCR (plain)"
                try LibraryFiles.write(Data(marker.utf8), to: BookFiles.recognitionMarker(in: directory))
            }
            try LibraryFiles.sync(sourceCopy)
            return Staged(directory: directory, chapters: chapters, toc: toc, languageSample: languageSample)
        } catch {
            LibraryFiles.remove(directory)
            throw error
        }
    }

    /// Converts every chapter in order and appends its UTF-8 text to the file; one
    /// chapter's text is in memory at a time. Also returns the start of the chapters, for
    /// `LanguageDetection` when the book declares no language.
    private func writeText(
        of source: OpenedSource, bookID: String, to url: URL
    ) throws(BookImportFailure) -> (chapters: [ChapterRecord], languageSample: String) {
        let count = source.book.chapterCount
        let file = try SyncedFileWriter(creating: url)
        var chapters: [ChapterRecord] = []
        chapters.reserveCapacity(count)
        var byteOffset = 0
        var hasText = false
        var sample = LanguageDetection.isUndeclared(source.metadata.language) ? LanguageSample() : nil
        progress(ImportProgress(stage: .converting, convertedChapters: 0, chapterCount: count))
        do throws(BookImportFailure) {
            for index in 0..<count {
                try BookLibrary.checkCancellation()
                let content: ChapterContent
                do {
                    content = try source.book.chapter(at: index)
                } catch {
                    throw OpenedSource.failure(for: error)
                }
                let bytes = Data(content.text.utf8)
                try file.append(bytes)
                chapters.append(ChapterRecord(bookID: bookID, index: index, content: content, byteOffset: byteOffset))
                byteOffset += bytes.count
                hasText = hasText || !bytes.isEmpty
                sample?.add(content)
                progress(ImportProgress(stage: .converting, convertedChapters: index + 1, chapterCount: count))
            }
            guard hasText else { throw .noText }
        } catch {
            file.abandon()
            throw error
        }
        try file.finish()
        return (chapters, sample?.text ?? "")
    }

    /// The image `BookMetadata.coverResource` names, as `cover.<ext>`. A book whose cover
    /// cannot be read or is of no type the app shows is imported without one.
    private func storeCover(of source: OpenedSource, in directory: URL) throws(BookImportFailure) {
        guard let name = source.metadata.coverResource,
              let data = try? source.book.resource(named: name),
              let fileExtension = CoverImageType.fileExtension(of: data)
        else { return }
        try LibraryFiles.write(data, to: directory.appendingPathComponent(BookFiles.coverFileName(extension: fileExtension)))
    }
}
