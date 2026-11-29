import Foundation
import Testing
import CoreModel
import ZIPFoundation
@testable import EPUBImport

/// Builds an EPUB (a ZIP) in memory and writes it to a temporary file.
struct EPUBBuilder {
    private(set) var files: [(name: String, data: Data)] = []

    static let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """

    /// Starts with the mimetype and a container.xml pointing at OEBPS/content.opf.
    init(withContainer: Bool = true) {
        add("mimetype", "application/epub+zip")
        if withContainer { add("META-INF/container.xml", Self.containerXML) }
    }

    mutating func add(_ name: String, _ text: String) {
        add(name, data: Data(text.utf8))
    }

    /// Adds a file, replacing one of the same name.
    mutating func add(_ name: String, data: Data) {
        files.removeAll { $0.name == name }
        files.append((name, data))
    }

    func write() throws -> URL {
        let archive = try Archive(accessMode: .create)
        for file in files {
            let data = file.data
            try archive.addEntry(
                with: file.name,
                type: .file,
                uncompressedSize: Int64(data.count),
                compressionMethod: .deflate,
                provider: { position, size in
                    data.subdata(in: Int(position)..<Int(position) + size)
                }
            )
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("hb-epub-test-\(UUID().uuidString).epub")
        try #require(archive.data).write(to: url)
        return url
    }

    /// Writes the book, opens it, and deletes the file again when the closure returns.
    func withBook<T>(_ body: (EPUBBook) throws -> T) throws -> T {
        let url = try write()
        defer { try? FileManager.default.removeItem(at: url) }
        return try body(EPUBBook(url: url))
    }

    /// The archive keeps its file handle, so the book stays readable after the file is unlinked.
    func open() throws -> EPUBBook {
        try withBook { $0 }
    }
}

func xhtml(title: String = "", head: String = "", body: String) -> String {
    """
    <?xml version="1.0" encoding="utf-8"?>
    <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
    <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
    <head><title>\(title)</title>\(head)</head>
    <body>
    \(body)
    </body>
    </html>
    """
}

/// Converts one content document; every image href resolves to "res:<href>".
func convert(_ document: String) throws -> ConvertedDocument {
    try #require(ContentConverter.convert(Data(document.utf8)) { "res:" + $0 })
}

extension String {
    /// UTF-16 range of the first occurrence of `needle`.
    func utf16Range(of needle: String) -> Range<Int>? {
        let range = (self as NSString).range(of: needle)
        return range.location == NSNotFound ? nil : range.location..<(range.location + range.length)
    }

    func utf16Substring(_ range: Range<Int>) -> String {
        (self as NSString).substring(with: NSRange(location: range.lowerBound, length: range.count))
    }
}
