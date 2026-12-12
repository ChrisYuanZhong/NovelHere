import EPUBImport
import Foundation

/// Telling an FB2 book by its content: plain FB2 is XML whose root element is
/// `FictionBook`; the zipped form is a ZIP that holds an `.fb2` entry and no other book.
extension FB2Book {
    /// Bytes of the head `matches(head:)` looks at, at most.
    public static let headSampleSize = 8192

    /// Whether these first bytes of a file (`headSampleSize` is plenty) start an FB2
    /// document: an XML declaration, comments, processing instructions and a DOCTYPE may
    /// come first, then the root element `FictionBook` (any namespace prefix). UTF-8, UTF-16
    /// (with a byte-order mark or without, as `FB2Encoding` tells it) and the single-byte
    /// encodings (windows-1251, KOI8-R) are read.
    public static func matches(head: Data) -> Bool {
        rootElementName(in: head.prefix(headSampleSize))?.lowercased() == "fictionbook"
    }

    /// Whether a ZIP archive is a zipped FB2 book: it holds at least one `.fb2` entry, and
    /// neither an EPUB container nor an Office package (`[Content_Types].xml`), whose own
    /// importers come first. The entry is only looked at by name here; `init(url:)` refuses
    /// one that is no FB2 document.
    public static func matches(archive: EPUBArchive) -> Bool {
        !archive.contains("META-INF/container.xml") && !archive.contains("[Content_Types].xml")
            && !bookEntryCandidates(in: archive).isEmpty
    }

    /// The `.fb2` entries of an archive, by name; resource forks and macOS metadata folders
    /// left by archivers are not books.
    static func bookEntryCandidates(in archive: EPUBArchive) -> [String] {
        archive.names.filter { name in
            let lowered = name.lowercased()
            let last = lowered.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? lowered
            return lowered.hasSuffix(".fb2") && !lowered.hasPrefix("__macosx/") && !last.hasPrefix("._")
        }.sorted()
    }

    /// The local name of the first element, after the prolog; nil when the sample ends first
    /// or holds something else (text, a broken prolog).
    static func rootElementName(in head: Data) -> String? {
        let bytes: [UInt8]
        if head.starts(with: [0xFF, 0xFE]) {
            bytes = Array(String(decoding: utf16Units(head.dropFirst(2), bigEndian: false), as: UTF16.self).utf8)
        } else if head.starts(with: [0xFE, 0xFF]) {
            bytes = Array(String(decoding: utf16Units(head.dropFirst(2), bigEndian: true), as: UTF16.self).utf8)
        } else if let encoding = FB2Encoding.utf16Encoding(of: head) {
            // UTF-16 without a byte-order mark, told by the zero bytes of "<?" or "<F".
            bytes = Array(String(decoding: utf16Units(head, bigEndian: encoding == .utf16BigEndian), as: UTF16.self).utf8)
        } else {
            // ASCII markup reads the same in UTF-8 and every single-byte encoding; other bytes
            // are only ever skipped over.
            bytes = Array(head)
        }
        var scanner = PrologScanner(bytes: bytes)
        return scanner.rootElementName()
    }

    private static func utf16Units(_ data: Data, bigEndian: Bool) -> [UInt16] {
        let bytes = Array(data)
        return stride(from: 0, to: bytes.count - 1, by: 2).map { index in
            bigEndian
                ? UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1])
                : UInt16(bytes[index + 1]) << 8 | UInt16(bytes[index])
        }
    }
}

/// Walks an XML prolog byte by byte to the root element's name. Every step moves forward,
/// so it ends on any input.
private struct PrologScanner {
    let bytes: [UInt8]
    var index = 0

    init(bytes: [UInt8]) {
        self.bytes = bytes
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { index = 3 }
    }

    mutating func rootElementName() -> String? {
        while true {
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
            guard index < bytes.count, bytes[index] == UInt8(ascii: "<") else { return nil }
            if starts(with: "<?") {
                guard skip(past: "?>") else { return nil }
            } else if starts(with: "<!--") {
                guard skip(past: "-->") else { return nil }
            } else if starts(with: "<!") {
                guard skipDeclaration() else { return nil }
            } else {
                index += 1
                let start = index
                while index < bytes.count, !isNameEnd(bytes[index]) { index += 1 }
                guard index < bytes.count, index > start else { return nil }
                let name = String(decoding: bytes[start..<index], as: UTF8.self)
                return name.split(separator: ":").last.map(String.init)
            }
        }
    }

    private func starts(with marker: String) -> Bool {
        bytes[index...].starts(with: marker.utf8)
    }

    /// Moves past the next `marker`; false when there is none.
    private mutating func skip(past marker: String) -> Bool {
        let pattern = Array(marker.utf8)
        var position = index + 1
        while position + pattern.count <= bytes.count {
            if bytes[position..<position + pattern.count].elementsEqual(pattern) {
                index = position + pattern.count
                return true
            }
            position += 1
        }
        return false
    }

    /// A DOCTYPE, whose internal subset in brackets may hold `>`, as may quoted literals.
    private mutating func skipDeclaration() -> Bool {
        var position = index + 2
        var inSubset = false
        var quote: UInt8?
        while position < bytes.count {
            let byte = bytes[position]
            if let open = quote {
                if byte == open { quote = nil }
            } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                quote = byte
            } else if byte == UInt8(ascii: "[") {
                inSubset = true
            } else if byte == UInt8(ascii: "]") {
                inSubset = false
            } else if byte == UInt8(ascii: ">"), !inSubset {
                index = position + 1
                return true
            }
            position += 1
        }
        return false
    }

    private func isNameEnd(_ byte: UInt8) -> Bool {
        [0x20, 0x09, 0x0A, 0x0D, UInt8(ascii: ">"), UInt8(ascii: "/")].contains(byte)
    }
}
