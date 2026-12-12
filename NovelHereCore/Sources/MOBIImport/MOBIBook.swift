import CoreModel
import EPUBImport
import Foundation
import Synchronization

/// A DRM-free MOBI 6 or KF8 (AZW3) book, read with a PalmDB / MOBI / KF8 reader written
/// from public format descriptions (PLAN 4.4, decision 72).
///
/// Opening reads the PalmDB header, record 0 (the PalmDOC, MOBI and EXTH headers) and the
/// indexes, nothing more, so opening a book again just to read an image or its cover is
/// cheap. The text is decompressed the first time it is needed (`chapterCount` of a MOBI 6
/// book needs it) and kept for the book's life; chapters are then converted on demand, by
/// EPUBImport's HTML converter, independently of each other and from any thread.
///
/// A combined file holds a MOBI 6 book and a KF8 book of the same text; the KF8 half is
/// read (it has the better markup), and the MOBI 6 half when the KF8 half is damaged.
///
/// Chapters are the MOBI 6 text cut at its page breaks, or KF8's reassembled parts (one per
/// file of the book the publisher made). Images are named `image:<record>` and
/// stylesheets `flow:<number>` (`MOBIResourceName`).
public final class MOBIBook: BookSource {
    public let metadata: BookMetadata
    /// The book read is a KF8 book: an AZW3 file, or the KF8 half of a combined file.
    public let isKF8: Bool

    private let database: PalmDatabase
    private let section: Int
    private let header: MOBIHeader
    private let plan: Plan
    /// The first resource record (absolute); `kindle:embed` and `recindex` count from it.
    private let resourceBase: Int?

    private enum Plan: Sendable {
        case mobi6(ncx: [NCXEntry])
        case kf8(layout: KF8Layout, flows: [Range<Int>], ncx: [NCXEntry], guide: [GuideReference])
    }

    private struct State {
        var documents: Result<any ChapterDocuments, BookImportError>?
        /// Where the table of contents' anchors are, in the chapters converted so far: an
        /// import converts every chapter before it asks for `toc`, which then has none to
        /// convert again.
        var foundAnchors: [Int: [String: Int]] = [:]
        /// The headings of the chapters converted so far, for a book with no table of contents.
        var headings: [Int: [Heading]] = [:]
        var toc: [TOCEntry]?
    }

    private struct Heading {
        var title: String
        var level: Int
        var offset: Int
    }

    private let state = Mutex(State())
    /// The book's stylesheets, parsed once for all its parts (KF8 parts link the same few).
    private let stylesheets = HTMLStylesheetCache()

    /// - Throws: `BookImportError.unreadable`; `.unsupportedFormat` for anything that is not
    ///   a PalmDB book ("BOOKMOBI"), Topaz and KFX among them; `.drmProtected`; `.malformed`.
    public convenience init(url: URL) throws(BookImportError) {
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw BookImportError.unreadable }
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw BookImportError.unreadable
        }
        try self.init(data: data, fallbackTitle: url.deletingPathExtension().lastPathComponent)
    }

    /// - Parameter preferKF8: false reads the MOBI 6 half of a combined file (for tests).
    init(data: Data, fallbackTitle: String, preferKF8: Bool = true) throws(BookImportError) {
        let database = try PalmDatabase(data: data)
        guard database.typeCreator.elementsEqual(PalmDatabase.bookTypeCreator.utf8) else {
            throw BookImportError.unsupportedFormat
        }
        guard let first = database.record(0) else { throw BookImportError.malformed("no record 0") }
        let firstHeader = try MOBIHeader(record: first)

        var candidates: [(section: Int, header: MOBIHeader)] = []
        var kf8Half: (section: Int, header: MOBIHeader)?
        // Only a record that is a KF8 header is one: a boundary left over from a stripped
        // KF8 half can name an image, whose bytes would read as an encrypted header.
        if !firstHeader.isKF8, let boundary = Self.kf8Boundary(of: firstHeader, in: database),
           let record = database.record(boundary), MOBIHeader.isKF8Header(record) {
            do {
                kf8Half = (boundary, try MOBIHeader(record: record))
            } catch BookImportError.drmProtected {
                throw BookImportError.drmProtected
            } catch {
                // A damaged KF8 half: the MOBI 6 book is still there.
            }
        }
        if let kf8Half, preferKF8 { candidates.append(kf8Half) }
        candidates.append((0, firstHeader))

        var opened: (section: Int, header: MOBIHeader, plan: Plan)?
        var failure = BookImportError.malformed("no readable book")
        for candidate in candidates {
            do {
                let plan = try Self.plan(for: candidate.header, section: candidate.section, in: database)
                opened = (candidate.section, candidate.header, plan)
                break
            } catch {
                failure = error
            }
        }
        guard let opened else { throw failure }

        self.database = database
        section = opened.section
        header = opened.header
        plan = opened.plan
        isKF8 = opened.header.isKF8

        // Combined files keep their resources once, in the MOBI 6 half; the KF8 header's own
        // first resource record then points at no image.
        let ownBase = opened.header.firstResourceRecord.map { opened.section + $0 }
        if let ownBase, Self.isImage(record: ownBase, in: database) || opened.section == 0 {
            resourceBase = ownBase
        } else {
            resourceBase = firstHeader.firstResourceRecord ?? ownBase
        }

        let headers = opened.section == 0 ? [firstHeader] : [opened.header, firstHeader]
        metadata = MOBIMetadata.make(
            headers: headers, palmName: database.name, fallbackTitle: fallbackTitle,
            cover: Self.coverResource(headers: headers, base: resourceBase, in: database))
    }

    /// Whether the start of a file (its first 68 bytes or more) is a PalmDB book, MOBI 6 or
    /// KF8: "BOOKMOBI" as type and creator at byte 60.
    public static func matches(head: Data) -> Bool {
        let bytes = [UInt8](head.prefix(PalmDatabase.typeCreatorOffset + 8))
        return bytes.count == PalmDatabase.typeCreatorOffset + 8
            && bytes[PalmDatabase.typeCreatorOffset...].elementsEqual(PalmDatabase.bookTypeCreator.utf8)
    }

    /// Whether the start of a file is one of the Kindle formats NovelHere refuses: Topaz
    /// ("TPZ"), KFX ("CONT" container) and KFX's DRM wrapper ("\u{EA}DRMION\u{EE}").
    public static func isUnsupportedKindleFormat(head: Data) -> Bool {
        let bytes = [UInt8](head.prefix(8))
        return bytes.starts(with: Array("TPZ".utf8)) || bytes.starts(with: Array("CONT".utf8))
            || bytes.starts(with: [0xEA] + Array("DRMION".utf8) + [0xEE])
    }

    // MARK: BookSource

    public var chapterCount: Int {
        switch plan {
        case .kf8(let layout, _, _, _):
            return layout.parts.count
        case .mobi6:
            // A text that cannot be read is one chapter whose conversion reports why.
            return (try? documents())?.count ?? 1
        }
    }

    /// The table of contents: the NCX index, else the book's own contents page, else the
    /// chapters' headings. Entries that point inside a chapter need it converted to find the
    /// offset (`chapter(at:)` notes it), so this is worked out on first use and kept.
    public var toc: [TOCEntry] {
        if let cached = state.withLock({ $0.toc }) { return cached }
        guard let documents = try? documents() else { return [] }
        let entries = documents.toc.isEmpty ? headingEntries(documents) : anchoredEntries(documents)
        state.withLock { $0.toc = entries }
        return entries
    }

    public func chapter(at index: Int) throws -> ChapterContent {
        let documents = try documents()
        guard (0..<documents.count).contains(index) else { throw BookImportError.chapterOutOfRange(index) }
        let document = try convert(index, of: documents)

        let entries = documents.tocByChapter[index] ?? []
        let wanted = Set(entries.compactMap(\.anchor))
        let found = document.anchors.filter { wanted.contains($0.key) }
        let headings = documents.toc.isEmpty ? Self.headings(in: document) : []
        state.withLock { state in
            state.foundAnchors[index] = found
            if documents.toc.isEmpty { state.headings[index] = headings }
        }

        let tocTitle = entries.first { !$0.title.isEmpty }?.title
        let titles = [tocTitle, document.headingTitle, document.documentTitle].compactMap { $0 }
        // EPUB's rule (`FrontMatterHeuristic`), chapters for spine items: the guide's types,
        // a picture-only cover page, and short pages near the ends whose titles or text say
        // they are a copyright page or maker's notes (版权, 制作说明).
        let cover = metadata.coverResource
        let isFrontMatter = FrontMatterHeuristic.isFrontMatter(.init(
            spineIndex: index, spineCount: documents.count, isLinear: true,
            declaredTypes: (documents.declaredTypes[index] ?? []).union(document.leadingTypes), titles: titles,
            text: document.text,
            showsCoverImage: cover.map { cover in document.attachments.contains { $0.resourceName == cover } } ?? false))
        return ChapterContent(
            title: titles.first ?? "",
            text: document.text,
            styleRuns: document.styleRuns,
            attachments: document.attachments,
            isFrontMatter: isFrontMatter)
    }

    /// An image (`image:<record>`, as attachments and the cover name it) or a KF8
    /// stylesheet (`flow:<number>`).
    public func resource(named name: String) throws -> Data {
        switch MOBIResourceName(name) {
        case .image(let record):
            guard let resourceBase, record >= resourceBase, Self.isImage(record: record, in: database),
                  let range = database.recordRange(record)
            else { throw BookImportError.resourceNotFound(name) }
            // As an EPUB book's resources are (the last record runs to the end of the file).
            guard range.count <= EPUBArchive.maxResourceSize else {
                throw BookImportError.malformed("image record \(record) of \(range.count) bytes")
            }
            guard let data = database.recordData(record) else { throw BookImportError.resourceNotFound(name) }
            return data
        case .flow(let number):
            guard case .kf8 = plan, let data = try documents().flow(number) else {
                throw BookImportError.resourceNotFound(name)
            }
            return data
        case nil:
            throw BookImportError.resourceNotFound(name)
        }
    }

    // MARK: Opening

    /// The record number of a combined file's KF8 half: EXTH 121, else the record after a
    /// "BOUNDARY" record.
    private static func kf8Boundary(of header: MOBIHeader, in database: PalmDatabase) -> Int? {
        if let boundary = header.exth.integer(EXTHRecords.kf8Boundary), boundary > 0, boundary < database.recordCount {
            return boundary
        }
        let marker = Array("BOUNDARY".utf8)
        for index in (header.textRecordCount + 1)..<max(database.recordCount - 1, header.textRecordCount + 1)
        where database.recordPrefix(index, length: 9) == marker {
            return index + 1
        }
        return nil
    }

    private static func plan(for header: MOBIHeader, section: Int, in database: PalmDatabase) throws(BookImportError) -> Plan {
        let ncxIndex = MOBIIndex.optional(header.ncxIndex, in: database, section: section, encoding: header.encoding)
        let ncx = NCXEntry.entries(of: ncxIndex)
        guard header.isKF8 else { return .mobi6(ncx: ncx) }

        // Without a readable FDST the whole text is taken for the first flow: the parts
        // never reach past it into the stylesheets.
        let flows = header.fdstRecord.flatMap { database.record(section + $0) }.flatMap(Self.flows(in:)) ?? []
        let flowLength = flows.first.map(\.count) ?? header.textLength
        let skeletons = try header.skeletonIndex.map { record throws(BookImportError) in
            try MOBIIndex(database: database, firstRecord: section + record, encoding: header.encoding)
        }
        let fragments = try header.fragmentIndex.map { record throws(BookImportError) in
            try MOBIIndex(database: database, firstRecord: section + record, encoding: header.encoding)
        }
        let layout = try KF8Layout(skeletons: skeletons, fragments: fragments, flowLength: flowLength)

        var guide: [GuideReference] = []
        if let index = MOBIIndex.optional(header.guideIndex, in: database, section: section, encoding: header.encoding) {
            for entry in index.entries {
                guard let fragment = entry.value(6, at: 0), let offset = entry.value(6, at: 1),
                      let position = layout.position(fragment: fragment, offset: offset)
                else { continue }
                guide.append(GuideReference(type: index.name(of: entry).lowercased(), position: position))
            }
        }
        return .kf8(layout: layout, flows: flows, ncx: ncx, guide: guide)
    }

    /// The FDST record: "FDST", the offset of its table, the number of flows, then each
    /// flow's start and end in the text.
    private static func flows(in record: [UInt8]) -> [Range<Int>]? {
        guard record.hasMagic("FDST"), let tableOffset = record.uint32(at: 4), let count = record.uint32(at: 8),
              (1...4096).contains(count)
        else { return nil }
        var flows: [Range<Int>] = []
        for index in 0..<count {
            guard let start = record.uint32(at: tableOffset + 8 * index), let end = record.uint32(at: tableOffset + 8 * index + 4)
            else { return nil }
            flows.append(start..<max(start, end))
        }
        return flows
    }

    /// EXTH 201 (an offset from the first image record), else EXTH 129 (a `kindle:embed`
    /// link), else the thumbnail (EXTH 202); only a record that holds an image counts.
    private static func coverResource(headers: [MOBIHeader], base: Int?, in database: PalmDatabase) -> String? {
        guard let base else { return nil }
        var candidates: [Int] = []
        for header in headers {
            if let offset = header.exth.integer(EXTHRecords.coverOffset), offset != 0xFFFF_FFFF {
                candidates.append(base + offset)
            }
        }
        for header in headers {
            if let link = header.exth.string(EXTHRecords.coverURI, encoding: header.encoding),
               let number = KindleLink.embedNumber(link), number > 0 {
                candidates.append(base + number - 1)
            }
        }
        for header in headers {
            if let offset = header.exth.integer(EXTHRecords.thumbnailOffset), offset != 0xFFFF_FFFF {
                candidates.append(base + offset)
            }
        }
        return candidates.first { isImage(record: $0, in: database) }.map { MOBIResourceName.image(record: $0).name }
    }

    private static func isImage(record: Int, in database: PalmDatabase) -> Bool {
        record > 0 && (database.recordPrefix(record, length: ImageSignature.headLength).map(ImageSignature.isImage) ?? false)
    }

    // MARK: Text

    /// The chapters' documents, made when first needed and kept.
    private func documents() throws(BookImportError) -> any ChapterDocuments {
        try state.withLock { state throws(BookImportError) -> any ChapterDocuments in
            if let result = state.documents { return try result.get() }
            let result = Result<any ChapterDocuments, BookImportError> { () throws(BookImportError) -> any ChapterDocuments in
                let text = try TextRecords.load(database, section: section, header: header)
                switch plan {
                case .mobi6(let ncx):
                    return MOBI6Chapters(text: text, encoding: header.encoding, ncx: ncx)
                case .kf8(let layout, let flows, let ncx, let guide):
                    return KF8Chapters(text: text, flows: flows, layout: layout, ncx: ncx, guide: guide, encoding: header.encoding)
                }
            }
            state.documents = result
            return try result.get()
        }
    }

    /// - Throws: `.tooLong` for a chapter document larger than an EPUB book's content
    ///   documents may be (`EPUBArchive.maxDocumentSize`): parsing one takes many times its
    ///   size in memory, and decompression (HUFF/CDIC above all) can make one from a few
    ///   bytes of file.
    private func convert(_ index: Int, of documents: any ChapterDocuments) throws(BookImportError) -> HTMLDocument {
        let size = documents.documentSize(at: index)
        guard size <= EPUBArchive.maxDocumentSize else {
            throw BookImportError.tooLong
        }
        let data = documents.document(at: index)
        guard data.count <= EPUBArchive.maxDocumentSize else {
            throw BookImportError.tooLong
        }
        let database = database
        let base = resourceBase
        let hasFlows = isKF8
        let resolve = { (href: String) -> String? in
            Self.resolve(href, base: base, hasFlows: hasFlows, in: database)
        }
        let loadStylesheet = { (name: String) -> Data? in
            guard case .flow(let number) = MOBIResourceName(name) else { return nil }
            return documents.flow(number)
        }
        // KF8 parts are the publisher's XHTML files; MOBI 6 text is HTML, with unquoted
        // attribute values (`filepos`, `align`) the XML parser would take for text.
        // Nil only for no bytes at all (an empty part): an empty chapter.
        return HTMLConverter.convert(
            data, resolveResource: resolve, loadStylesheet: loadStylesheet, stylesheetCache: stylesheets,
            syntax: isKF8 ? .xhtml : .html)
            ?? HTMLDocument()
    }

    /// The resource name an href of the book's HTML stands for.
    private static func resolve(_ href: String, base: Int?, hasFlows: Bool, in database: PalmDatabase) -> String? {
        if hasFlows, let number = KindleLink.flowNumber(href) {
            // Stylesheets only: a flow shown as a picture is SVG, which the reader cannot draw.
            let mime = KindleLink.mimeType(href)
            return number >= 1 && (mime == nil || mime == "text/css") ? MOBIResourceName.flow(number).name : nil
        }
        let number: Int?
        if href.hasPrefix(MOBIResourceName.recordIndexScheme) {
            number = Int(href.dropFirst(MOBIResourceName.recordIndexScheme.count))
        } else {
            number = KindleLink.embedNumber(href)
        }
        guard let base, let number, number >= 1, number <= database.recordCount else { return nil }
        let record = base + number - 1
        return isImage(record: record, in: database) ? MOBIResourceName.image(record: record).name : nil
    }

    // MARK: Table of contents

    private func anchoredEntries(_ documents: any ChapterDocuments) -> [TOCEntry] {
        var anchors = state.withLock { $0.foundAnchors }
        return documents.toc.map { entry in
            var offset = 0
            if let anchor = entry.anchor {
                if anchors[entry.chapterIndex] == nil {
                    // A chapter that cannot be converted has no anchors: its entries point at its start.
                    anchors[entry.chapterIndex] = (try? convert(entry.chapterIndex, of: documents))?.anchors ?? [:]
                }
                offset = anchors[entry.chapterIndex]?[anchor] ?? 0
            }
            return TOCEntry(title: entry.title, level: entry.level, chapterIndex: entry.chapterIndex, utf16Offset: offset)
        }
    }

    /// A book without a table of contents gets its chapters' headings: those of the top two
    /// levels the book uses.
    private func headingEntries(_ documents: any ChapterDocuments) -> [TOCEntry] {
        var known = state.withLock { $0.headings }
        var all: [(chapter: Int, heading: Heading)] = []
        for index in 0..<documents.count {
            if known[index] == nil { known[index] = (try? convert(index, of: documents)).map(Self.headings) ?? [] }
            all += (known[index] ?? []).map { (index, $0) }
        }
        guard let top = all.map(\.heading.level).min() else { return [] }
        return all.filter { $0.heading.level <= top + 1 }.prefix(NCXEntry.maxEntries).map {
            TOCEntry(title: $0.heading.title, level: $0.heading.level - top, chapterIndex: $0.chapter, utf16Offset: $0.heading.offset)
        }
    }

    private static func headings(in document: HTMLDocument) -> [Heading] {
        document.styleRuns.compactMap { run in
            guard case .heading(let level) = run.kind, var title = document.text.substring(utf16Range: run.range).map(String.init)
            else { return nil }
            title.removeAll { $0 == ChapterContent.attachmentPlaceholder }
            title = TextNormalizer.normalizeLine(title)
            return title.isEmpty ? nil : Heading(title: title, level: level, offset: run.range.lowerBound)
        }
    }
}
