import CoreModel
import EPUBImport
import Foundation
import TXTImport

/// A single HTML or XHTML file (decision 72), converted the way an EPUB chapter is
/// (`HTMLConverter`, with the same styles), then cut into chapters at its headings
/// (`ChapterSplitter`). Converted whole at opening; chapters are served from memory.
///
/// Only the file is imported, so external stylesheets and images by relative or remote
/// address are not available. Images (and stylesheets) carried in the file as `data:` URIs
/// are: they become resources the book serves ("image-1.png", ...).
public final class HTMLBook: BookSource {
    /// Largest file opened: the limit of an EPUB content document (`EPUBArchive.maxDocumentSize`),
    /// since the conversion is the same and takes many times the file's size in memory.
    public static let maxFileSize = EPUBArchive.maxDocumentSize
    /// How many of the file's first bytes `matches(head:)` looks at; pass at least this many
    /// (or the whole file when it is shorter).
    public static let sniffLength = HTMLSniffer.length

    public let metadata: BookMetadata
    public let toc: [TOCEntry]
    public var chapterCount: Int { chapters.count }
    /// Where the document's element ids (and `<a name>`s) are, for links within the file.
    public let anchors: [String: TextPosition]

    private let chapters: [ChapterContent]
    private let resources: [String: Data]

    /// True when the head is HTML or XHTML, strictly (`HTMLSniffer`): a doctype, an `<html>`
    /// start tag, or an XML declaration followed by either, after an optional byte order
    /// mark, whitespace and comments. A text file that merely starts by mentioning HTML is not.
    public static func matches(head: Data) -> Bool {
        HTMLSniffer.matches(head)
    }

    /// - Parameter chapterRules: the rules that find chapter headings in a document without
    ///   headings of its own (`ChapterRule.defaults`, or the user's TXT rules).
    /// - Throws: `BookImportError.unreadable`; `.malformed` when the file is larger than
    ///   `maxFileSize`; `.noText` when it has no text; `.unsupportedFormat` when no parser
    ///   makes a document of it.
    public init(url: URL, chapterRules: [ChapterRule] = ChapterRule.defaults) throws {
        let data = try SourceFile.read(url, limit: Self.maxFileSize)
        let embedded = EmbeddedResources()
        guard let converted = HTMLConverter.convert(
            data, resolveResource: { embedded.register($0) }, loadStylesheet: { embedded.stylesheet(named: $0) })
        else { throw BookImportError.unsupportedFormat }

        let document = RichDocument(converted)
        guard !document.text.isEmpty else { throw BookImportError.noText }
        let split = ChapterSplitter.split(document, settings: ChapterSplitter.Settings(rules: chapterRules))
        chapters = split.chapters
        toc = split.toc
        anchors = split.anchors
        // Only the images the chapters show: a URI met in a parse that lost to the other is none
        // of the book's, and stylesheets have been read.
        let used = Set(split.chapters.flatMap { $0.attachments.map(\.resourceName) })
        resources = embedded.resources.filter { used.contains($0.key) }

        let head = HTMLHead(data)
        metadata = BookMetadata(
            title: head.title ?? converted.documentTitle ?? split.title ?? SourceFile.title(of: url),
            author: head.author, language: head.language)
    }

    public func chapter(at index: Int) throws -> ChapterContent {
        guard chapters.indices.contains(index) else { throw BookImportError.chapterOutOfRange(index) }
        return chapters[index]
    }

    /// An image the file carries as a `data:` URI, by the name its attachment gives.
    public func resource(named name: String) throws -> Data {
        guard let data = resources[name] else { throw BookImportError.resourceNotFound(name) }
        return data
    }
}
