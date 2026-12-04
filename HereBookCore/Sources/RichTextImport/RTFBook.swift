import CoreModel
import Foundation
import TXTImport
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// An RTF document, read with the system's RTF reader (decision 72) and converted whole at
/// opening (`RTFConverter`, `ChapterSplitter`); chapters are then served from memory.
///
/// The reader decodes the text the way RTF declares it: `\ansicpgN` code pages (936 is GBK),
/// `\'hh` bytes in them and `\uN` escapes. It is safe off the main thread (unlike the
/// system's HTML reader, which this module never uses); call `init` off the main thread all
/// the same, as it converts the whole document. Measured on a Mac: a 20 MB generated RTF
/// (6.8 million characters) reads in about 0.75 s at a peak of about 135 MB; what the
/// conversion holds is bounded by `maxCharacters` and `maxRuns`.
///
/// Footnotes and endnotes, which the reader drops, are taken out of the RTF before it reads
/// it and read after the text (`RTFNotes`): the text refers to them by "[n]", raised, and
/// they follow the chapter that first does, as DOCX's do. Images are not kept in this
/// version: a picture in the RTF leaves no trace in the text.
public final class RTFBook: BookSource {
    /// Largest file opened, as for TXT. What the import holds grows with the characters and
    /// the runs of formatting rather than with the bytes (`maxCharacters`, `maxRuns`): 64 MB
    /// of RTF is about 8 million characters of Chinese (`\'hh\'hh` for each) but over 50
    /// million of English, so the file's size alone does not bound it.
    public static let maxFileSize = 64 << 20
    /// Longest text converted, in UTF-16 units: the conversion holds the whole document at
    /// about 55 bytes a character (measured on a Mac: 14 million characters of English RTF,
    /// 16 MB, peaked at 800 MB; 56 million, 63 MB, at 3 GB). Sixteen million is many novels.
    public static let maxCharacters = 16 << 20
    /// Most runs of formatting converted (stretches the reader sets alike): each costs the
    /// conversion about 600 bytes (measured: a million runs, 8 MB of `{\b a}{\i a}\par`,
    /// peaked at 700 MB; 63 MB of it at 4.9 GB). A novel has a few for each paragraph.
    public static let maxRuns = 1 << 20

    public let metadata: BookMetadata
    public let toc: [TOCEntry]
    public var chapterCount: Int { chapters.count }

    private let chapters: [ChapterContent]

    /// True when the head (the file's first bytes; 16 are enough) is RTF: `{\rtf` after an
    /// optional UTF-8 byte order mark and whitespace.
    public static func matches(head: Data) -> Bool {
        RTFInput.matches(head)
    }

    /// - Parameter chapterRules: the rules that find chapter headings in text that marks
    ///   none by its size (`ChapterRule.defaults`, or the user's TXT rules).
    /// - Throws: `BookImportError.unreadable`; `.unsupportedFormat` when the file is no RTF;
    ///   `.malformed` when it is larger than `maxFileSize`, nests its groups deeper than
    ///   `RTFInput.maxDepth`, the reader refuses it, or its text is longer than
    ///   `maxCharacters` or has more than `maxRuns` runs; `.noText` when it has no text.
    public convenience init(url: URL, chapterRules: [ChapterRule] = ChapterRule.defaults) throws {
        try self.init(url: url, chapterRules: chapterRules, maxCharacters: Self.maxCharacters, maxRuns: Self.maxRuns)
    }

    /// `init(url:chapterRules:)` with other limits than `maxCharacters` and `maxRuns`.
    init(url: URL, chapterRules: [ChapterRule], maxCharacters: Int, maxRuns: Int) throws {
        let data = try SourceFile.read(url, limit: Self.maxFileSize)
        guard let input = try RTFInput.prepared(data) else { throw BookImportError.unsupportedFormat }

        var attributes: NSDictionary?
        let string: NSAttributedString
        do {
            string = try NSAttributedString(
                data: input.rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: &attributes)
        } catch {
            throw BookImportError.malformed("the RTF reader refused the file")
        }

        guard string.length <= maxCharacters else {
            throw BookImportError.malformed("longer than \(maxCharacters) characters")
        }
        let notes = RTFNotes.resolve(string, notes: input.notes)
        let document = try RTFConverter.convert(
            notes.body, rules: HeadingRules(rules: chapterRules), maxRuns: maxRuns, references: notes.references,
            notes: notes.notes)
        guard !document.text.isEmpty else { throw BookImportError.noText }
        let split = ChapterSplitter.split(document, settings: ChapterSplitter.Settings(rules: chapterRules))
        chapters = split.chapters
        toc = split.toc

        func info(_ key: String) -> String? {
            (attributes?[key] as? String).map(TextNormalizer.normalizeLine).flatMap { $0.isEmpty ? nil : $0 }
        }
        metadata = BookMetadata(
            title: info("NSTitleDocumentAttribute") ?? SourceFile.title(of: url),
            author: info("NSAuthorDocumentAttribute"))
    }

    public func chapter(at index: Int) throws -> ChapterContent {
        guard chapters.indices.contains(index) else { throw BookImportError.chapterOutOfRange(index) }
        return chapters[index]
    }

    /// Images are not kept, so there are no resources.
    public func resource(named name: String) throws -> Data {
        throw BookImportError.resourceNotFound(name)
    }
}
