import Foundation
import Synchronization
import CoreModel

/// A chapter together with the EPUB-specific details the shared model has no place for.
public struct EPUBChapter: Sendable, Equatable {
    public let content: ChapterContent
    /// Footnote reference markers (`epub:type="noteref"`, superscript links), as UTF-16 ranges
    /// in `content.text`, sorted. They stay in the text; a reader-aloud can skip them.
    public let noteReferenceRanges: [Range<Int>]
}

/// An EPUB 2 or EPUB 3 book.
///
/// Opening reads only the container, the package document and the table of contents.
/// Chapters are parsed on demand, independently of each other, and may be requested from
/// any thread. A chapter index is a position in the spine.
public final class EPUBBook: BookSource {
    public let metadata: BookMetadata
    public let chapterCount: Int
    /// True for pre-paginated (fixed-layout) books, which are shown with simplified layout.
    public let isFixedLayout: Bool

    private let archive: EPUBArchive
    private let spine: [OPFPackage.SpineItem]
    private let rawTOC: [RawTOCEntry]
    /// Title of the first TOC entry that points at each spine item.
    private let tocTitles: [Int: String]
    /// Guide and landmark types per spine item.
    private let declaredTypes: [Int: Set<String>]
    private let resolvedTOC = Mutex<[TOCEntry]?>(nil)

    /// - Throws: `BookImportError.unreadable`, `.unsupportedFormat` (not a ZIP, or no EPUB container),
    ///   `.drmProtected`, or `.malformed`.
    public init(url: URL) throws {
        let archive = try EPUBArchive(url: url)
        try DRMCheck.verifyUnprotected(archive)
        let package = try OPFPackage.load(from: archive)
        guard !package.spine.isEmpty else {
            throw BookImportError.malformed("empty spine")
        }

        var spineIndex: [String: Int] = [:]
        for (index, item) in package.spine.enumerated() where spineIndex[item.entryName] == nil {
            spineIndex[item.entryName] = index
        }

        // EPUB 3 navigation document first; the NCX if there is none or it lists nothing.
        var toc: [RawTOCEntry] = []
        var references = package.guide
        if let nav = package.navEntry, let data = try? archive.data(named: nav) {
            toc = TOCParser.parseNav(data, entryName: nav, archive: archive, spineIndex: spineIndex)
            references += TOCParser.parseLandmarks(data, entryName: nav, archive: archive)
        }
        if toc.isEmpty, let ncx = package.ncxEntry, let data = try? archive.data(named: ncx) {
            toc = TOCParser.parseNCX(data, entryName: ncx, archive: archive, spineIndex: spineIndex)
        }

        // A chapter is named after the first entry that links to it; a bare label that only
        // borrowed its position is the last resort.
        var titles: [Int: String] = [:]
        for entry in toc.filter({ !$0.inheritsTarget }) + toc.filter(\.inheritsTarget)
        where titles[entry.chapterIndex] == nil && !entry.title.isEmpty {
            titles[entry.chapterIndex] = entry.title
        }
        var types: [Int: Set<String>] = [:]
        if let index = package.navEntry.flatMap({ spineIndex[$0] }) {
            types[index] = [FrontMatterHeuristic.navigationDocumentType]
        }
        for reference in references {
            if let index = spineIndex[reference.entryName] {
                types[index, default: []].insert(reference.type)
            }
        }

        self.archive = archive
        spine = package.spine
        rawTOC = toc
        tocTitles = titles
        declaredTypes = types
        chapterCount = package.spine.count
        isFixedLayout = package.isFixedLayout
        metadata = BookMetadata(
            title: package.title ?? url.deletingPathExtension().lastPathComponent,
            author: package.author,
            language: package.language,
            identifier: package.identifier,
            coverResource: package.coverImageEntry
        )
    }

    /// The table of contents, with `level` taken from the nesting in the nav document or NCX.
    /// Entries that point at an anchor (`chapter.xhtml#id`) need that chapter parsed to find the
    /// offset, so this is worked out on first use and then cached.
    public var toc: [TOCEntry] {
        if let cached = resolvedTOC.withLock({ $0 }) { return cached }

        var anchors: [Int: [String: Int]] = [:]
        let entries = rawTOC.map { entry in
            var offset = 0
            if let fragment = entry.fragment {
                if anchors[entry.chapterIndex] == nil {
                    anchors[entry.chapterIndex] = (try? convert(at: entry.chapterIndex))?.anchors ?? [:]
                }
                offset = anchors[entry.chapterIndex]?[fragment] ?? 0
            }
            return TOCEntry(title: entry.title, level: entry.level, chapterIndex: entry.chapterIndex, utf16Offset: offset)
        }
        resolvedTOC.withLock { $0 = entries }
        return entries
    }

    public func chapter(at index: Int) throws -> ChapterContent {
        try detailedChapter(at: index).content
    }

    /// Like `chapter(at:)`, with the footnote reference ranges.
    public func detailedChapter(at index: Int) throws -> EPUBChapter {
        let document = try convert(at: index)
        let item = spine[index]
        let titles = [tocTitles[index], document.headingTitle, document.documentTitle].compactMap { $0 }
        let cover = metadata.coverResource
        let isFrontMatter = FrontMatterHeuristic.isFrontMatter(.init(
            spineIndex: index,
            spineCount: spine.count,
            isLinear: item.isLinear,
            declaredTypes: (declaredTypes[index] ?? []).union(document.leadingTypes),
            titles: titles,
            text: document.text,
            showsCoverImage: cover != nil && document.attachments.contains { $0.resourceName == cover }
        ))
        let content = ChapterContent(
            title: titles.first ?? "",
            text: document.text,
            styleRuns: document.styleRuns,
            attachments: document.attachments,
            isFrontMatter: isFrontMatter
        )
        return EPUBChapter(content: content, noteReferenceRanges: document.noteReferences)
    }

    /// Raw bytes of an archive entry (image, stylesheet, font, ...), by exact entry name
    /// as found in `ChapterContent.Attachment.resourceName` or `BookMetadata.coverResource`.
    public func resource(named name: String) throws -> Data {
        try archive.data(named: name, limit: EPUBArchive.maxResourceSize)
    }

    private func convert(at index: Int) throws -> ConvertedDocument {
        guard spine.indices.contains(index) else {
            throw BookImportError.chapterOutOfRange(index)
        }
        let item = spine[index]
        // An image placed directly in the spine becomes a page holding just that image.
        if item.mediaType.hasPrefix("image/") {
            let attachment = ChapterContent.Attachment(utf16Offset: 0, resourceName: item.entryName)
            return ConvertedDocument(text: String(ChapterContent.attachmentPlaceholder), attachments: [attachment])
        }
        let data = try archive.data(named: item.entryName)
        guard !data.isEmpty else { return ConvertedDocument() }
        let archive = archive
        let converted = ContentConverter.convert(data) { href in
            archive.resolve(href: href, relativeTo: item.entryName)?.entryName
        }
        guard let converted else {
            throw BookImportError.malformed("unparseable content document: \(item.entryName)")
        }
        return converted
    }
}
