import CoreModel
import Foundation
import TXTImport

/// A Markdown file (`.md`, `.markdown`; decision 72), parsed with Foundation's full Markdown
/// syntax (`MarkdownConverter`) and cut into chapters at its headings (`ChapterSplitter`).
/// Converted whole at opening; chapters are served from memory.
///
/// Markdown has no signature to tell it by: the library takes a file for Markdown by its
/// extension. The text is UTF-8 or UTF-16 by byte order mark, valid UTF-8, else in the
/// encoding TXTImport detects (GB18030 for Chinese). YAML front matter gives the title and
/// author; else the title is the heading that names the book (`ChapterSplitter.Result.title`:
/// never a chapter's), else the file's name.
///
/// Only the file is imported: images by relative or remote address are dropped; images in
/// `data:` URIs become resources ("image-1.png", ...).
public final class MarkdownBook: BookSource {
    /// Largest file opened. Foundation's parser is slow (about a second for 4 MB, measured on
    /// a Mac, given in pieces: `MarkdownSource.pieceLength`); 16 MB is several long novels.
    public static let maxFileSize = 16 << 20
    /// Most style runs (emphasis, strong, headings, quotes, ...) a book may have. The
    /// conversion holds the whole document, at a few hundred bytes for each run: 4 MB of
    /// `*a*a*a…`, a million emphasis runs, peaked at 830 MB (measured on a Mac). A novel has
    /// a few for each paragraph.
    public static let maxRuns = 1 << 19

    public let metadata: BookMetadata
    public let toc: [TOCEntry]
    public var chapterCount: Int { chapters.count }

    private let chapters: [ChapterContent]
    private let resources: [String: Data]

    /// The extensions the library takes for Markdown, lowercased.
    public static let fileExtensions: Set<String> = ["md", "markdown"]

    /// - Parameter chapterRules: the rules that find chapter headings in a document without
    ///   headings of its own (`ChapterRule.defaults`, or the user's TXT rules).
    /// - Throws: `BookImportError.unreadable`; `.encodingUndetermined` when the bytes are no
    ///   text; `.malformed` when the file is larger than `maxFileSize`, has more than
    ///   `maxRuns` style runs, or has no text.
    public convenience init(url: URL, chapterRules: [ChapterRule] = ChapterRule.defaults) throws {
        try self.init(url: url, chapterRules: chapterRules, maxRuns: Self.maxRuns)
    }

    /// `init(url:chapterRules:)` with another limit than `maxRuns`.
    init(url: URL, chapterRules: [ChapterRule], maxRuns: Int) throws {
        let source = try MarkdownSource(SourceFile.read(url, limit: Self.maxFileSize))
        let embedded = EmbeddedResources()
        var converter = MarkdownConverter(embedded: embedded, maxRuns: maxRuns)
        for input in source.parserInputs() {
            try converter.add(input)
        }
        let document = converter.finish()
        guard !document.text.isEmpty else { throw BookImportError.malformed("no text") }
        let split = ChapterSplitter.split(document, settings: ChapterSplitter.Settings(rules: chapterRules))
        chapters = split.chapters
        toc = split.toc
        resources = embedded.resources
        metadata = BookMetadata(
            title: source.title ?? split.title ?? SourceFile.title(of: url), author: source.author)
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
