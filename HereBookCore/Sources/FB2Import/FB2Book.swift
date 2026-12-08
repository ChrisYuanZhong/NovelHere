import CoreModel
import EPUBImport
import Foundation

/// A FictionBook 2 book (FB2 2.0 and 2.1): plain `.fb2`, or zipped (`.fb2.zip`, a ZIP
/// holding the `.fb2`).
///
/// FB2 is one XML document, so it is read whole by `init`: the description gives the
/// metadata, the bodies the chapters (converted there and held as text, a few MB for a
/// long novel), and the `<binary>` elements the images, cut out of the markup before it is
/// parsed (`FB2Binaries`) and kept base64-encoded until `resource(named:)` decodes one.
/// Images are named by their binary's `id`.
///
/// Every byte is the file's to choose: sizes are capped (`Limits`), the markup apart from
/// the images as an EPUB content document is, nesting is cut off where libxml2 stops
/// anyway, and entities are never expanded (`LXDocument`).
public final class FB2Book: BookSource {
    /// The largest FB2 document read: the plain file, or the entry inflated from a ZIP.
    /// Long novels are a few MB; images in base64 can add tens. The library refuses a larger
    /// file as too large before it is opened.
    public static let maxDocumentSize = 128 << 20

    /// The caps on what a book may make the importer hold.
    struct Limits: Sendable {
        /// `FB2Book.maxDocumentSize`; smaller in tests.
        var maxDocumentBytes = FB2Book.maxDocumentSize
        /// The largest markup parsed: the document without its binaries, in UTF-8. Parsing
        /// takes many times the markup's size in memory, so it gets an EPUB content
        /// document's limit; a longer book is `.tooLarge` with this limit (one in a legacy
        /// encoding reaches it smaller: Cyrillic doubles in UTF-8).
        var maxMarkupBytes = EPUBArchive.maxDocumentSize
        /// The largest image handed out, decoded; larger binaries are left out.
        var maxResourceBytes = 32 << 20
        /// The most `.fb2` entries of one ZIP looked at to find the largest.
        var maxArchiveCandidates = 16
    }

    public let metadata: BookMetadata
    public let toc: [TOCEntry]
    private let chapters: [ChapterContent]
    /// Binary id -> its base64 text, as in the file.
    private let binaries: [String: Data]
    private let limits: Limits

    public var chapterCount: Int { chapters.count }

    /// - Throws: `BookImportError.unreadable`, `.unsupportedFormat` (neither FB2 nor a ZIP
    ///   holding one), `.tooLarge` (the document, or its markup, over `Limits`),
    ///   `.malformed` (a broken document), or `.noText` (one with no text).
    public convenience init(url: URL) throws {
        try self.init(url: url, limits: Limits())
    }

    init(url: URL, limits: Limits) throws {
        let data = try Self.documentData(at: url, limits: limits)
        guard Self.matches(head: data.prefix(Self.headSampleSize)) else {
            throw BookImportError.unsupportedFormat
        }
        let (markup, extracted) = FB2Binaries.extract(from: FB2Encoding.utf8Document(data))
        // A long book of text alone can have more markup than this while its file is under
        // the document's limit: too large, not broken.
        guard markup.count <= limits.maxMarkupBytes else {
            throw BookImportError.tooLarge(limitBytes: limits.maxMarkupBytes)
        }
        guard let document = LXDocument.parseXML(markup), let root = document.root, root.name == "fictionbook" else {
            throw BookImportError.malformed("unparseable FB2 document")
        }

        var binaries: [String: Data] = [:]
        // Base64 holds 3 bytes in 4 characters; line breaks add a little.
        let maxEncodedLength = limits.maxResourceBytes / 3 * 4 + limits.maxResourceBytes / 16 + 1024
        for binary in extracted where binaries[binary.id] == nil {
            if binary.encoded.count <= maxEncodedLength { binaries[binary.id] = binary.encoded }
        }

        let bodies = root.children(named: "body")
        guard let mainIndex = bodies.firstIndex(where: { !Self.isNotesBody($0) }) else {
            throw BookImportError.malformed("no body")
        }
        let description = FB2Description(root: root)
        var converter = FB2Converter(binaryIDs: Set(binaries.keys), language: description.language)
        converter.convertMainBody(bodies[mainIndex])
        for (index, body) in bodies.enumerated() where index != mainIndex {
            converter.convertNotesBody(body)
        }
        guard !converter.chapters.isEmpty else {
            throw BookImportError.noText
        }

        metadata = BookMetadata(
            title: description.title ?? Self.fileTitle(url),
            author: description.author,
            language: description.language,
            identifier: description.identifier,
            coverResource: description.coverID.flatMap { binaries[$0] != nil ? $0 : nil })
        chapters = converter.chapters
        toc = converter.toc
        self.binaries = binaries
        self.limits = limits
    }

    public func chapter(at index: Int) throws -> ChapterContent {
        guard chapters.indices.contains(index) else { throw BookImportError.chapterOutOfRange(index) }
        return chapters[index]
    }

    /// The decoded image of the `<binary>` whose id is `name`.
    public func resource(named name: String) throws -> Data {
        guard let encoded = binaries[name] else { throw BookImportError.resourceNotFound(name) }
        guard let data = Self.decodeBase64(encoded), !data.isEmpty else {
            throw BookImportError.malformed("undecodable binary: \(name)")
        }
        guard data.count <= limits.maxResourceBytes else {
            throw BookImportError.malformed("binary too large: \(name)")
        }
        return data
    }

    // MARK: Reading the file

    private static let zipMagic: [UInt8] = [0x50, 0x4B, 0x03, 0x04]

    /// The FB2 document's bytes: the file itself, or the book entry of a ZIP.
    private static func documentData(at url: URL, limits: Limits) throws -> Data {
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw BookImportError.unreadable }
        let head: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            head = try handle.read(upToCount: zipMagic.count) ?? Data()
        } catch {
            throw BookImportError.unreadable
        }
        if head.starts(with: zipMagic) {
            return try bookEntryData(in: EPUBArchive(url: url), limits: limits)
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size <= limits.maxDocumentBytes else { throw BookImportError.tooLarge(limitBytes: limits.maxDocumentBytes) }
        do {
            return try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw BookImportError.unreadable
        }
    }

    /// The largest `.fb2` entry of the archive (only one, almost always), by the size its
    /// header declares: only that one is inflated, or the next when it cannot be read. An
    /// entry that declares more than the document's limit is too large (not inflated), as the
    /// plain file would be; when no entry can be read, the largest one's error is thrown.
    private static func bookEntryData(in archive: EPUBArchive, limits: Limits) throws -> Data {
        let candidates = bookEntryCandidates(in: archive).prefix(limits.maxArchiveCandidates)
        guard !candidates.isEmpty else { throw BookImportError.unsupportedFormat }
        // Stable: among equal sizes the names keep their order.
        let sizes = candidates.map { archive.declaredSize(of: $0) ?? 0 }
        let largestFirst = sizes.indices
            .sorted { sizes[$0] != sizes[$1] ? sizes[$0] > sizes[$1] : $0 < $1 }
            .map { candidates[candidates.startIndex + $0] }
        var firstError: (any Error)?
        for name in largestFirst {
            if let size = archive.declaredSize(of: name), size > UInt64(max(limits.maxDocumentBytes, 0)) {
                firstError = firstError ?? BookImportError.tooLarge(limitBytes: limits.maxDocumentBytes)
                continue
            }
            do {
                return try archive.data(named: name, limit: limits.maxDocumentBytes)
            } catch {
                firstError = firstError ?? error
            }
        }
        throw firstError ?? BookImportError.unsupportedFormat
    }

    /// The file's name without ".fb2", ".zip" or ".fb2.zip": the title of a book that has none.
    private static func fileTitle(_ url: URL) -> String {
        var name = url.lastPathComponent
        for suffix in [".zip", ".fb2"] where name.lowercased().hasSuffix(suffix) && name.count > suffix.count {
            name.removeLast(suffix.count)
        }
        return name
    }

    // MARK: Markup helpers

    /// Bodies of notes or comments, which come after the main body.
    static func isNotesBody(_ body: LXNode) -> Bool {
        guard let name = body.attribute("name")?.trimmingCharacters(in: .whitespaces).lowercased() else { return false }
        return ["notes", "comments", "footnotes"].contains(name)
    }

    /// An image's link (`l:href`, `xlink:href`, or unprefixed in sloppy files).
    static func href(of image: LXNode) -> String? {
        image.attribute("href", prefix: "l") ?? image.attribute("href", prefix: "xlink") ?? image.attribute("href")
    }

    /// The binary id a link names: "#cover.jpg" -> "cover.jpg"; nil for none.
    static func binaryID(href: String?) -> String? {
        guard var id = href?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        if id.hasPrefix("#") { id.removeFirst() }
        return id.isEmpty ? nil : id
    }

    /// Base64 as files have it: line breaks and stray characters ignored, padding optional.
    static func decodeBase64(_ encoded: Data) -> Data? {
        // Cleaned into an array over the raw bytes: appending to `Data` a byte at a time costs
        // many times Foundation's own decoding.
        var clean: [UInt8] = []
        clean.reserveCapacity(encoded.count + 3)
        encoded.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for byte in bytes {
                switch byte {
                case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                     UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "+"), UInt8(ascii: "/"):
                    clean.append(byte)
                case UInt8(ascii: "-"): clean.append(UInt8(ascii: "+"))
                case UInt8(ascii: "_"): clean.append(UInt8(ascii: "/"))
                default: continue
                }
            }
        }
        // A single leftover character carries no whole byte.
        if clean.count % 4 == 1 { clean.removeLast() }
        while clean.count % 4 != 0 { clean.append(UInt8(ascii: "=")) }
        return Data(base64Encoded: Data(clean))
    }
}
