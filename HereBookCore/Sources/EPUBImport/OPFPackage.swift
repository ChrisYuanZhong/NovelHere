import Foundation
import CoreModel

/// What the OPF package document says, with every href already resolved to an archive entry name.
struct OPFPackage: Sendable {
    struct SpineItem: Sendable, Equatable {
        var entryName: String
        var mediaType: String
        var isLinear: Bool
    }

    struct Reference: Sendable, Equatable {
        var type: String
        var entryName: String
    }

    var entryName: String
    var title: String?
    var author: String?
    var language: String?
    var identifier: String?
    var coverImageEntry: String?
    var spine: [SpineItem] = []
    /// EPUB 3 navigation document, if the manifest declares one.
    var navEntry: String?
    /// EPUB 2 NCX, from `spine@toc` or by media type.
    var ncxEntry: String?
    /// `<guide>` references (cover, title-page, ...).
    var guide: [Reference] = []
    var isFixedLayout = false

    private struct ManifestItem {
        var entryName: String?
        var mediaType: String
        var properties: [String]
    }

    static let containerEntry = "META-INF/container.xml"

    /// Finds the package document through META-INF/container.xml and parses it.
    static func load(from archive: EPUBArchive) throws -> OPFPackage {
        // Looked up like every href: producers differ in case and in slashes.
        guard let containerName = archive.canonicalName(for: containerEntry) else {
            throw BookImportError.unsupportedFormat
        }
        guard let container = LXDocument.parseXML(try archive.data(named: containerName))?.root else {
            throw BookImportError.malformed("container.xml is not XML")
        }
        let rootfiles = container.descendants(named: "rootfile")
        let preferred = rootfiles.first { $0.attribute("media-type") == "application/oebps-package+xml" } ?? rootfiles.first
        guard let path = preferred?.attribute("full-path"),
              let target = archive.resolve(href: path, relativeTo: "")
        else {
            throw BookImportError.malformed("container.xml names no package document")
        }
        return try parse(entryName: target.entryName, archive: archive)
    }

    private static func parse(entryName: String, archive: EPUBArchive) throws -> OPFPackage {
        guard let root = LXDocument.parseXML(try archive.data(named: entryName))?.root, root.name == "package" else {
            throw BookImportError.malformed("package document is not an OPF")
        }
        var package = OPFPackage(entryName: entryName)
        func resolve(_ href: String?) -> String? {
            href.flatMap { archive.resolve(href: $0, relativeTo: entryName)?.entryName }
        }

        // Manifest: by id (the first item with an id), and in document order, so that a book
        // with two items of a kind (two navigation documents, say) gets the first on every
        // import, never whichever a dictionary yields first.
        var manifest: [String: ManifestItem] = [:]
        var items: [ManifestItem] = []
        for element in root.child(named: "manifest")?.children(named: "item") ?? [] {
            guard let id = element.attribute("id"), manifest[id] == nil else { continue }
            let item = ManifestItem(
                entryName: resolve(element.attribute("href")),
                mediaType: (element.attribute("media-type") ?? "").lowercased(),
                properties: element.tokens("properties")
            )
            manifest[id] = item
            items.append(item)
        }

        // Metadata. OPF 1 nests the Dublin Core elements one level deeper, so search descendants.
        let metadata = root.child(named: "metadata")
        func values(_ name: String) -> [LXNode] {
            (metadata?.descendants(named: name) ?? []).filter { !TextNormalizer.normalizeLine($0.textContent).isEmpty }
        }
        func text(_ node: LXNode?) -> String? {
            node.map { TextNormalizer.normalizeLine($0.textContent) }
        }
        package.title = text(values("title").first)
        package.language = text(values("language").first)

        // A creator's role: EPUB 2's opf:role, else an EPUB 3 role meta refining its id.
        var refinedRoles: [String: String] = [:]
        for meta in metadata?.descendants(named: "meta") ?? [] where meta.attribute("property") == "role" {
            guard let refines = meta.attribute("refines"), refines.hasPrefix("#") else { continue }
            let id = String(refines.dropFirst())
            if refinedRoles[id] == nil { refinedRoles[id] = TextNormalizer.normalizeLine(meta.textContent) }
        }
        let creators = values("creator")
        let authors = creators.filter { creator in
            let role = creator.attribute("role", prefix: "opf") ?? creator.attribute("id").flatMap { refinedRoles[$0] }
            return (role ?? "aut") == "aut"
        }
        let names = (authors.isEmpty ? Array(creators.prefix(1)) : authors).compactMap(text)
        package.author = names.isEmpty ? nil : names.joined(separator: ", ")

        let identifiers = values("identifier")
        let uniqueID = root.attribute("unique-identifier")
        package.identifier = text(identifiers.first { uniqueID != nil && $0.attribute("id") == uniqueID } ?? identifiers.first)

        var coverID: String?
        for meta in metadata?.descendants(named: "meta") ?? [] {
            if meta.attribute("name") == "cover" {
                coverID = meta.attribute("content")
            }
            if meta.attribute("property") == "rendition:layout",
               TextNormalizer.normalizeLine(meta.textContent) == "pre-paginated" {
                package.isFixedLayout = true
            }
        }

        // Spine. Items whose file is missing from the archive are left out.
        let spine = root.child(named: "spine")
        for itemref in spine?.children(named: "itemref") ?? [] {
            guard let id = itemref.attribute("idref"), let item = manifest[id], let name = item.entryName else { continue }
            let linear = itemref.attribute("linear")?.lowercased() != "no"
            package.spine.append(SpineItem(entryName: name, mediaType: item.mediaType, isLinear: linear))
        }

        // Table of contents documents.
        package.navEntry = items.first { $0.properties.contains("nav") }?.entryName
        package.ncxEntry = spine?.attribute("toc").flatMap { manifest[$0]?.entryName }
            ?? items.first { $0.mediaType == "application/x-dtbncx+xml" }?.entryName

        // Guide.
        for reference in root.child(named: "guide")?.children(named: "reference") ?? [] {
            guard let type = reference.attribute("type")?.lowercased(), let name = resolve(reference.attribute("href")) else { continue }
            package.guide.append(Reference(type: type, entryName: name))
        }

        // Cover image: EPUB 3 property, then the EPUB 2 meta (which should hold a manifest id
        // but sometimes holds the href), then a guide reference that points straight at an image.
        func isImage(_ item: ManifestItem) -> Bool { item.mediaType.hasPrefix("image/") }
        package.coverImageEntry =
            items.first { $0.properties.contains("cover-image") && $0.entryName != nil }?.entryName
            ?? coverID.flatMap { manifest[$0] }.flatMap { isImage($0) ? $0.entryName : nil }
            ?? resolve(coverID).flatMap { name in items.contains { $0.entryName == name && isImage($0) } ? name : nil }
            ?? package.guide.first { ref in
                ref.type == "cover" && items.contains { $0.entryName == ref.entryName && isImage($0) }
            }?.entryName

        return package
    }
}

/// Detects DRM from the container's META-INF files.
enum DRMCheck {
    /// Font obfuscation is not DRM: the text is readable and fonts are not used.
    static let fontObfuscationAlgorithms: Set<String> = [
        "http://www.idpf.org/2008/embedding",
        "http://ns.adobe.com/pdf/enc#RC",
    ]

    static let encryptionEntry = "META-INF/encryption.xml"
    /// Rights files of the common DRM schemes (Adobe ADEPT and others; Apple FairPlay).
    static let rightsEntries = ["META-INF/rights.xml", "META-INF/sinf.xml"]

    static func verifyUnprotected(_ archive: EPUBArchive) throws {
        // Same forgiving lookup as for hrefs, or a protected book with "Rights.xml" would open.
        if rightsEntries.contains(where: { archive.canonicalName(for: $0) != nil }) {
            throw BookImportError.drmProtected
        }
        guard let encryptionName = archive.canonicalName(for: encryptionEntry) else { return }
        guard let root = LXDocument.parseXML(try archive.data(named: encryptionName))?.root else {
            throw BookImportError.malformed("encryption.xml is not XML")
        }
        for encrypted in root.descendants(named: "encrypteddata") {
            let algorithm = encrypted.child(named: "encryptionmethod")?.attribute("Algorithm") ?? ""
            if !fontObfuscationAlgorithms.contains(algorithm) {
                throw BookImportError.drmProtected
            }
        }
    }
}
