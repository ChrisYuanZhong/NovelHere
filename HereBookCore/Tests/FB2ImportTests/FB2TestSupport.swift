import CoreModel
import Foundation
import Testing
import ZIPFoundation
@testable import FB2Import

// Books written for these tests: every text here is our own.

enum FB2Fixture {
    static let coverPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data("cover image body".utf8)
    static let picturePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data("picture body".utf8)

    /// A whole FB2 document around `bodies` (the `<body>` elements and anything after them).
    static func document(
        description: String = FB2Fixture.description, bodies: String, binaries: String = "",
        encoding: String = "utf-8"
    ) -> String {
        """
        <?xml version="1.0" encoding="\(encoding)"?>
        <FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
        \(description)
        \(bodies)
        \(binaries)
        </FictionBook>
        """
    }

    static let description = """
        <description>
          <title-info>
            <genre>prose</genre>
            <author><first-name>Anna</first-name><middle-name>K.</middle-name><last-name>Rowe</last-name></author>
            <author><nickname>Quill</nickname></author>
            <book-title>The Harbor Road</book-title>
            <coverpage><image l:href="#cover.png"/></coverpage>
            <lang>en</lang>
          </title-info>
          <document-info>
            <author><nickname>file maker</nickname></author>
            <id>3F2504E0-4F89-11D3-9A0C-0305E82C3301</id>
          </document-info>
        </description>
        """

    static func binary(id: String, _ data: Data, contentType: String = "image/png") -> String {
        "<binary id=\"\(id)\" content-type=\"\(contentType)\">\(data.base64EncodedString(options: .lineLength76Characters))</binary>"
    }

    /// Writes `data` to a temporary file and opens it; the file is gone when this returns.
    static func open(_ data: Data, fileName: String = "book.fb2", limits: FB2Book.Limits = .init()) throws -> FB2Book {
        let url = temporaryURL(fileName)
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try FB2Book(url: url, limits: limits)
    }

    static func open(_ document: String, fileName: String = "book.fb2") throws -> FB2Book {
        try open(Data(document.utf8), fileName: fileName)
    }

    static func temporaryURL(_ fileName: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("hb-fb2-\(UUID().uuidString)-\(fileName)")
    }

    /// A ZIP archive (deflated) of these entries.
    static func zip(_ entries: [(name: String, data: Data)]) throws -> Data {
        let archive = try Archive(accessMode: .create)
        for entry in entries {
            let data = entry.data
            try archive.addEntry(
                with: entry.name, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate,
                provider: { position, size in data.subdata(in: Int(position)..<Int(position) + size) })
        }
        return try #require(archive.data)
    }
}

extension ChapterContent {
    /// The text a run covers.
    func text(of run: StyleRun) -> String {
        text.substring(utf16Range: run.range).map(String.init) ?? ""
    }

    /// The texts of the runs of one kind, in order.
    func texts(of kind: StyleRun.Kind) -> [String] {
        styleRuns.filter { $0.kind == kind }.map(text(of:))
    }

    /// The paragraphs.
    var paragraphs: [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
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

extension String {
    /// UTF-16 range of the first occurrence of `needle`.
    func utf16Range(of needle: String) -> Range<Int>? {
        let range = (self as NSString).range(of: needle)
        return range.location == NSNotFound ? nil : range.location..<(range.location + range.length)
    }
}
