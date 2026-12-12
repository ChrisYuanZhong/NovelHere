import CoreModel
import Foundation
import Testing
import ZIPFoundation
@testable import DOCXImport

// Documents written for these tests: every text here is our own.

/// Builds a Word document (a ZIP of XML parts) the way Word lays one out.
struct DOCXBuilder {
    static let namespaces = """
        xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" \
        xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" \
        xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
        xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture" \
        xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office" \
        xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" \
        xmlns:wps="http://schemas.microsoft.com/office/word/2010/wordprocessingShape" \
        xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math"
        """
    static let relationshipType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
    static let mainType = "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"

    var body: String
    var styles: String?
    var numbering: String?
    var footnotes: String?
    var endnotes: String?
    var core: (title: String?, creator: String?, language: String?)?
    var mainPart = "word/document.xml"
    var mainContentType = DOCXBuilder.mainType
    var media: [(name: String, data: Data)] = []
    /// Extra relationships of the main part: (id, type's last segment, target, external).
    var relationships: [(id: String, type: String, target: String, external: Bool)] = []
    var extraEntries: [(name: String, data: Data)] = []

    init(body: String) {
        self.body = body
    }

    var entries: [(name: String, data: Data)] {
        var overrides = ["<Override PartName=\"/\(mainPart)\" ContentType=\"\(mainContentType)\"/>"]
        var rootRelationships = [
            "<Relationship Id=\"rId1\" Type=\"\(Self.relationshipType)officeDocument\" Target=\"\(mainPart)\"/>"
        ]
        var mainRelationships: [String] = []
        var parts: [(String, Data)] = []
        let folder = (mainPart as NSString).deletingLastPathComponent
        func addPart(_ name: String, type: String, xml: String) {
            parts.append((folder + "/" + name, Data(xml.utf8)))
            mainRelationships.append(
                "<Relationship Id=\"rId\(type)\" Type=\"\(Self.relationshipType)\(type)\" Target=\"\(name)\"/>")
        }
        if let styles { addPart("styles.xml", type: "styles", xml: Self.part("styles", styles)) }
        if let numbering { addPart("numbering.xml", type: "numbering", xml: Self.part("numbering", numbering)) }
        if let footnotes { addPart("footnotes.xml", type: "footnotes", xml: Self.part("footnotes", footnotes)) }
        if let endnotes { addPart("endnotes.xml", type: "endnotes", xml: Self.part("endnotes", endnotes)) }
        for relationship in relationships {
            let mode = relationship.external ? " TargetMode=\"External\"" : ""
            mainRelationships.append(
                "<Relationship Id=\"\(relationship.id)\" Type=\"\(Self.relationshipType)\(relationship.type)\" Target=\"\(relationship.target)\"\(mode)/>")
        }
        if let core {
            func element(_ name: String, _ value: String?) -> String { value.map { "<dc:\(name)>\($0)</dc:\(name)>" } ?? "" }
            let xml = """
                <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" \
                xmlns:dc="http://purl.org/dc/elements/1.1/">\(element("title", core.title))\(element("creator", core.creator))\(element("language", core.language))</cp:coreProperties>
                """
            parts.append(("docProps/core.xml", Data(xml.utf8)))
            rootRelationships.append(
                "<Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties\" Target=\"docProps/core.xml\"/>")
            overrides.append("<Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/>")
        }
        let types = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
            <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
            <Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/>\
            \(overrides.joined())</Types>
            """
        let document = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <w:document \(Self.namespaces)><w:body>\(body)<w:sectPr/></w:body></w:document>
            """
        var all: [(name: String, data: Data)] = [
            ("[Content_Types].xml", Data(types.utf8)),
            ("_rels/.rels", Data(Self.relationshipsXML(rootRelationships).utf8)),
            (mainPart, Data(document.utf8)),
            ("\(folder)/_rels/\((mainPart as NSString).lastPathComponent).rels", Data(Self.relationshipsXML(mainRelationships).utf8)),
        ]
        all += parts.map { (name: $0.0, data: $0.1) }
        all += media
        all += extraEntries
        return all
    }

    static func part(_ root: String, _ content: String) -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><w:\(root) \(namespaces)>\(content)</w:\(root)>"
    }

    static func relationshipsXML(_ relationships: [String]) -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(relationships.joined())</Relationships>
        """
    }

    func archiveData() throws -> Data {
        try zip(entries)
    }

    func open() throws -> DOCXBook {
        try DOCXFixture.open(try archiveData())
    }
}

enum DOCXFixture {
    static let picturePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data("picture body".utf8)

    static func temporaryURL(_ fileName: String = "document.docx") -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("nh-docx-\(UUID().uuidString)-\(fileName)")
    }

    /// Writes `data` to a temporary file and opens it; the file is gone when this returns.
    static func open(_ data: Data, fileName: String = "document.docx") throws -> DOCXBook {
        let url = temporaryURL(fileName)
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try DOCXBook(url: url)
    }
}

/// A ZIP archive (deflated) of these entries.
func zip(_ entries: [(name: String, data: Data)]) throws -> Data {
    let archive = try Archive(accessMode: .create)
    for entry in entries {
        let data = entry.data
        try archive.addEntry(
            with: entry.name, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate,
            provider: { position, size in data.subdata(in: Int(position)..<Int(position) + size) })
    }
    return try #require(archive.data)
}

// MARK: Markup shorthands

/// A paragraph: `<w:p>` with the given properties and content.
func p(_ content: String, style: String? = nil, properties: String = "") -> String {
    let styleElement = style.map { "<w:pStyle w:val=\"\($0)\"/>" } ?? ""
    let pPr = styleElement.isEmpty && properties.isEmpty ? "" : "<w:pPr>\(styleElement)\(properties)</w:pPr>"
    return "<w:p>\(pPr)\(content)</w:p>"
}

/// A run of text with run properties.
func r(_ text: String, _ properties: String = "") -> String {
    let rPr = properties.isEmpty ? "" : "<w:rPr>\(properties)</w:rPr>"
    return "<w:r>\(rPr)<w:t xml:space=\"preserve\">\(text)</w:t></w:r>"
}

/// A paragraph of one plain run.
func para(_ text: String, style: String? = nil, properties: String = "") -> String {
    p(r(text), style: style, properties: properties)
}

extension ChapterContent {
    func text(of run: StyleRun) -> String {
        text.substring(utf16Range: run.range).map(String.init) ?? ""
    }

    /// The texts of the runs of one kind, in order.
    func texts(of kind: StyleRun.Kind) -> [String] {
        styleRuns.filter { $0.kind == kind }.map(text(of:))
    }

    var paragraphs: [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
}

extension String {
    /// UTF-16 range of the first occurrence of `needle`.
    func utf16Range(of needle: String) -> Range<Int>? {
        let range = (self as NSString).range(of: needle)
        return range.location == NSNotFound ? nil : range.location..<(range.location + range.length)
    }
}

/// A small deterministic generator (SplitMix64), so a failing fuzz case can be replayed.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
