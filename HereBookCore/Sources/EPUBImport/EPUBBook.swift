import Foundation
import Synchronization
import CoreModel

/// An EPUB 2 or EPUB 3 book.
///
/// Opening reads only the container, the package document and the table of contents.
/// Chapters are parsed on demand, independently of each other, and may be requested from
/// any thread. A chapter index is a position in the spine.
public final class EPUBBook: BookSource {
    public let metadata: BookMetadata
    public let chapterCount: Int
    /// True for pre-paginated (fixed-layout) books. Not stored with the book: the notice
    /// PLAN 4.3 asks for such books ("简化排版") is not built.
    public let isFixedLayout: Bool

    private let archive: EPUBArchive
    private let spine: [OPFPackage.SpineItem]
    private let rawTOC: [RawTOCEntry]
    /// Title of the first TOC entry that points at each spine item.
    private let tocTitles: [Int: String]
    /// Guide and landmark types per spine item.
    private let declaredTypes: [Int: Set<String>]
    /// The anchors TOC entries point at (`chapter.xhtml#id`), per spine item.
    private let tocFragments: [Int: Set<String>]
    /// Where those anchors are, in the chapters converted so far: an import converts every
    /// chapter before it asks for `toc`, which then has none to convert again.
    private let foundAnchors = Mutex<[Int: [String: Int]]>([:])
    private let resolvedTOC = Mutex<[TOCEntry]?>(nil)
    /// The book's style sheets, each parsed once for all the chapters that link it.
    private let stylesheets = HTMLStylesheetCache()
    /// The entry an href in a directory resolved to (nil: none): chapters in one folder link
    /// the same sheets, and resolving an href in the archive costs more than looking it up.
    private let resolvedSheets = Mutex<[String: String?]>([:])
    private static let maxResolvedSheets = 1024

    /// Largest style sheet entry read (`CSSStyleSheet.maxTextSize`): a sheet can carry fonts as
    /// data URLs ahead of its rules.
    static let maxStylesheetEntrySize = CSSStyleSheet.maxTextSize

    /// Largest total of the content documents the spine lists, repeats counted (as MOBI's
    /// text cap): a few hundred KB of file must not inflate without bound.
    static let maxSpineSize = 256 * 1024 * 1024

    /// - Throws: `BookImportError.unreadable`, `.unsupportedFormat` (not a ZIP, or no EPUB container),
    ///   `.drmProtected`, `.tooLarge` (a spine over `maxSpineSize`), or `.malformed`.
    public init(url: URL) throws {
        let archive = try EPUBArchive(url: url)
        try DRMCheck.verifyUnprotected(archive)
        let package = try OPFPackage.load(from: archive)
        guard !package.spine.isEmpty else {
            throw BookImportError.malformed("empty spine")
        }
        // Each content document is capped, but one may be listed any number of times: the
        // spine's total is capped too (`data(named:)` refuses an entry longer than declared).
        let spineSize = package.spine.reduce(UInt64(0)) { $0 + (archive.declaredSize(of: $1.entryName) ?? 0) }
        guard spineSize <= UInt64(Self.maxSpineSize) else {
            throw BookImportError.tooLarge(limitBytes: Self.maxSpineSize)
        }

        var spineIndex: [String: Int] = [:]
        for (index, item) in package.spine.enumerated() where spineIndex[item.entryName] == nil {
            spineIndex[item.entryName] = index
        }

        // EPUB 3 navigation document first; the NCX if there is none or it lists nothing.
        var toc: [RawTOCEntry] = []
        var references = package.guide
        if let nav = package.navEntry, let data = try? archive.data(named: nav), let root = TOCParser.navigationRoot(data) {
            toc = TOCParser.parseNav(root, entryName: nav, archive: archive, spineIndex: spineIndex)
            references += TOCParser.parseLandmarks(root, entryName: nav, archive: archive)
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
        var fragments: [Int: Set<String>] = [:]
        for entry in toc {
            if let fragment = entry.fragment { fragments[entry.chapterIndex, default: []].insert(fragment) }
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
        tocFragments = fragments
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
    /// offset (`chapter(at:)` notes it), so this is worked out on first use and then cached.
    public var toc: [TOCEntry] {
        if let cached = resolvedTOC.withLock({ $0 }) { return cached }

        var anchors = foundAnchors.withLock { $0 }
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
        let document = try convert(at: index)
        if let wanted = tocFragments[index] {
            let found = document.anchors.filter { wanted.contains($0.key) }
            foundAnchors.withLock { $0[index] = found }
        }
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
            showsCoverImage: cover != nil && document.attachments.contains { $0.resourceName == cover },
            lengthOutsideNavigation: document.lengthOutsideNavigation
        ))
        return ChapterContent(
            title: titles.first ?? "",
            text: document.text,
            styleRuns: document.styleRuns,
            attachments: document.attachments,
            isFrontMatter: isFrontMatter
        )
    }

    /// Raw bytes of an archive entry (image, stylesheet, font, ...), by exact entry name
    /// as found in `ChapterContent.Attachment.resourceName` or `BookMetadata.coverResource`.
    public func resource(named name: String) throws -> Data {
        try archive.data(named: name, limit: EPUBArchive.maxResourceSize)
    }

    /// One spine item converted. `linkingStylesheets: false` leaves the linked style sheets
    /// out (the tests compare: only the style runs may differ).
    func convert(at index: Int, linkingStylesheets: Bool = true) throws -> ConvertedDocument {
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
        let converted = ContentConverter.convert(
            data,
            resolveResource: { href in archive.resolve(href: href, relativeTo: item.entryName)?.entryName },
            stylesheets: linkingStylesheets ? stylesheetSource(for: item.entryName) : nil)
        guard let converted else {
            throw BookImportError.malformed("unparseable content document: \(item.entryName)")
        }
        return converted
    }

    /// The style sheets a content document links, resolved in the archive (an `@import`
    /// relative to the sheet that has it) and parsed once per book.
    private func stylesheetSource(for document: String) -> StylesheetSource {
        let archive = archive
        let cache = stylesheets
        func sheet(_ href: String, relativeTo base: String) -> (sheet: CSSStyleSheet, name: String)? {
            // "#..." would be the document (or sheet) itself.
            guard !href.trimmingCharacters(in: .whitespaces).hasPrefix("#") else { return nil }
            let directory = base.lastIndex(where: { $0 == "/" || $0 == "\\" }).map { base[..<$0] } ?? ""
            let key = directory + "\u{0}" + href
            let name: String?
            if let known = resolvedSheets.withLock({ $0[key] }) {
                name = known
            } else {
                name = archive.resolve(href: href, relativeTo: base)?.entryName
                resolvedSheets.withLock { if $0.count < Self.maxResolvedSheets { $0[key] = name } }
            }
            guard let name,
                  let sheet = cache.sheet(named: name, load: { try? archive.data(named: name, limit: Self.maxStylesheetEntrySize) })
            else { return nil }
            return (sheet, name)
        }
        return StylesheetSource(
            linked: { sheet($0, relativeTo: document) },
            imported: { sheet($0, relativeTo: $1 ?? document) })
    }
}
