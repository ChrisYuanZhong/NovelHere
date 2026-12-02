import CoreModel
import EPUBImport
import Foundation

/// The Open Packaging Conventions side of a Word document (ECMA-376 Part 2): which part is
/// the main document, what each part's relationships point at, and the core properties.
struct DOCXPackage {
    struct Relationship: Sendable {
        var id: String
        /// The relationship type URI.
        var type: String
        /// The archive entry the target names; nil for an external target or a missing part.
        var entryName: String?
    }

    static let contentTypesName = "[Content_Types].xml"
    /// The largest part parsed: the main document of a long novel is a few MB.
    static let maxPartBytes = EPUBArchive.maxDocumentSize

    let archive: EPUBArchive
    /// Entry name of the main document part (`word/document.xml` as Word writes it).
    let mainPart: String
    let rootRelationships: [Relationship]
    let mainRelationships: [Relationship]

    /// - Throws: `BookImportError.unsupportedFormat` when the archive holds no Word document.
    init(archive: EPUBArchive) throws {
        guard let mainPart = Self.mainDocumentPart(in: archive) else { throw BookImportError.unsupportedFormat }
        self.archive = archive
        self.mainPart = mainPart
        rootRelationships = Self.relationships(of: "", in: archive)
        mainRelationships = Self.relationships(of: mainPart, in: archive)
    }

    /// The main document part: the target of the package's `officeDocument` relationship when
    /// the content types call it a Word document (or it is Word's usual name), else a part
    /// the content types call one, else `word/document.xml`.
    static func mainDocumentPart(in archive: EPUBArchive) -> String? {
        guard let typesName = archive.canonicalName(for: contentTypesName),
              let types = try? archive.data(named: typesName, limit: 4 << 20),
              let root = LXDocument.parseXML(types)?.root, root.name == "types"
        else { return nil }
        var wordParts: [String] = []
        for override in root.children(named: "override") {
            guard let type = override.attribute("ContentType"), isWordMainType(type),
                  let part = override.attribute("PartName"),
                  let name = archive.resolve(href: part, relativeTo: "")?.entryName else { continue }
            wordParts.append(name)
        }
        let target = relationships(of: "", in: archive).first { $0.type.hasSuffix("/officeDocument") }?.entryName
        if let target, wordParts.contains(target) || target == "word/document.xml" { return target }
        if let part = wordParts.first { return part }
        return archive.canonicalName(for: "word/document.xml")
    }

    /// The content types of a Word document's main part: documents and templates, with or
    /// without macros.
    static func isWordMainType(_ type: String) -> Bool {
        let type = type.lowercased()
        return ["wordprocessingml.document.main", "wordprocessingml.template.main", "ms-word.document.macroenabled.main",
                "ms-word.template.macroenabledtemplate.main"].contains { type.contains($0) }
    }

    /// The relationships of `part` ("" for the package itself), from its `_rels` part.
    static func relationships(of part: String, in archive: EPUBArchive) -> [Relationship] {
        let components = part.split(separator: "/", omittingEmptySubsequences: true)
        let directory = components.dropLast().joined(separator: "/")
        let relationshipsPart = (directory.isEmpty ? "" : directory + "/") + "_rels/" + (components.last.map(String.init) ?? "") + ".rels"
        guard let name = archive.canonicalName(for: relationshipsPart),
              let data = try? archive.data(named: name, limit: 4 << 20),
              let root = LXDocument.parseXML(data)?.root else { return [] }
        return root.children(named: "relationship").prefix(100_000).compactMap { element in
            guard let id = element.attribute("Id"), let type = element.attribute("Type") else { return nil }
            var entryName: String?
            if element.attribute("TargetMode")?.lowercased() != "external", let target = element.attribute("Target") {
                // Targets are relative to the source part's folder; "/" starts at the package root.
                entryName = archive.resolve(href: target, relativeTo: part.isEmpty ? "" : part)?.entryName
            }
            return Relationship(id: id, type: type, entryName: entryName)
        }
    }

    /// The part the main document's relationship of this type (its last path segment,
    /// "styles", "numbering", "footnotes" ...) points at.
    func mainPart(ofType type: String) -> String? {
        mainRelationships.first { $0.type.hasSuffix("/" + type) && $0.entryName != nil }?.entryName
    }

    /// A part's parsed XML root; nil when it is missing, too large or no XML.
    func root(of part: String?) -> (document: LXDocument, root: LXNode)? {
        guard let part, let data = try? archive.data(named: part, limit: Self.maxPartBytes),
              let document = LXDocument.parseXML(data), let root = document.root else { return nil }
        return (document, root)
    }

    // MARK: Core properties

    struct CoreProperties: Sendable {
        var title: String?
        var creator: String?
        var language: String?
        var identifier: String?
    }

    /// `docProps/core.xml` (or the part the package's core-properties relationship names):
    /// Dublin Core title, creator, language and identifier.
    func coreProperties() -> CoreProperties {
        let part = rootRelationships.first { $0.type.hasSuffix("/core-properties") }?.entryName
            ?? archive.canonicalName(for: "docProps/core.xml")
        guard let root = root(of: part)?.root else { return CoreProperties() }
        func value(_ name: String) -> String? {
            guard let text = root.child(named: name)?.textContent else { return nil }
            let line = TextNormalizer.normalizeLine(text)
            return line.isEmpty ? nil : String(line.prefix(500))
        }
        return CoreProperties(
            title: value("title"), creator: value("creator"), language: value("language"), identifier: value("identifier"))
    }
}
