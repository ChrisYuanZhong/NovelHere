import CoreModel
import Foundation

/// What a PDF says about itself before its pages are read: the header, an encryption
/// dictionary, and the title and author in its document information.
enum PDFFileFacts {
    /// "%PDF-" within the first 1,024 bytes, where the PDF specification lets readers find
    /// it (ISO 32000-1, annex H: some files carry a few bytes of junk before the header).
    static func looksLikePDF(_ head: Data) -> Bool {
        let marker = Array("%PDF-".utf8)
        let bytes = Array(head.prefix(1_024))
        guard bytes.count >= marker.count else { return false }
        return (0...(bytes.count - marker.count)).contains { start in
            bytes[start..<start + marker.count].elementsEqual(marker)
        }
    }

    /// How much of each end of the file is searched for an encryption dictionary.
    static let encryptionScanBytes = 256 * 1_024

    /// The trailer (or cross-reference stream) names an encryption dictionary: a file
    /// PDFKit cannot open that has one is protected rather than broken.
    static func mentionsEncryption(_ data: Data) -> Bool {
        let marker = Data("/Encrypt".utf8)
        return data.prefix(encryptionScanBytes).range(of: marker) != nil
            || data.suffix(encryptionScanBytes).range(of: marker) != nil
    }

    /// The security handler of the password every reader knows (ISO 32000-1, 7.6.3).
    static let standardSecurityHandler = "Standard"

    /// The security handler the file's encryption dictionary names (its `/Filter`):
    /// `standardSecurityHandler` for a password, another name for a DRM scheme (Adobe's
    /// ADEPT is "EBX_HANDLER", FileOpen "FOPN_foweb", a certificate "Adobe.PubSec"). Nil when
    /// no trailer at either end of the file (`encryptionScanBytes`) names an encryption
    /// dictionary, or it cannot be found. The dictionary is a plain object, never in an object
    /// stream (ISO 32000-1, 7.5.7), so its "N G obj" is in the bytes; the last one wins, as
    /// with incremental updates.
    static func securityHandler(_ data: Data) -> String? {
        data.withUnsafeBytes { buffer in
            let bytes = PDFBytes(buffer)
            let marker = Array("/Encrypt".utf8)
            // The last trailer first: the end of the file, then a linearized file's first page.
            let tail = max(bytes.count - encryptionScanBytes, 0)..<bytes.count
            let head = 0..<min(encryptionScanBytes, bytes.count)
            for region in tail.lowerBound == 0 ? [tail] : [tail, head] {
                // The region's last `/Encrypt` key decides (`/EncryptMetadata`, a key of the
                // dictionary itself, is another name): one look-up, whatever the file repeats.
                let value = bytes.lastOccurrence(of: marker, in: region) { start -> Int? in
                    let end = start + marker.count
                    return end >= bytes.count || !bytes.isRegular(bytes[end]) ? end : nil
                }
                if let value, let handler = bytes.handler(ofEncryptionValueAt: value) { return handler }
            }
            return nil
        }
    }

    /// A document title worth showing: what word processors and layout programs leave
    /// ("Microsoft Word - draft.docx", "Untitled-1", a file name) is none.
    static func title(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var title = TextNormalizer.normalizeLine(raw)
        for prefix in ["Microsoft Word - ", "Microsoft PowerPoint - "] where title.lowercased().hasPrefix(prefix.lowercased()) {
            title = String(title.dropFirst(prefix.count))
        }
        let extensions = ["doc", "docx", "rtf", "txt", "pdf", "indd", "odt", "pages", "tex", "dvi", "ps", "qxd", "qxp", "wpd", "html", "htm"]
        if let dot = title.lastIndex(of: "."), extensions.contains(title[title.index(after: dot)...].lowercased()) {
            return nil
        }
        let lowered = title.lowercased()
        let placeholders = ["untitled", "document", "title", "no title", "unknown", "无标题", "未命名"]
        if title.isEmpty || placeholders.contains(lowered) || lowered.hasPrefix("untitled-") || lowered.hasPrefix("document1") {
            return nil
        }
        return title
    }

    static func author(_ raw: Any?) -> String? {
        let text: String?
        switch raw {
        case let string as String: text = string
        case let strings as [String]: text = strings.joined(separator: ", ")
        default: text = nil
        }
        let author = text.map(TextNormalizer.normalizeLine) ?? ""
        let placeholders = ["unknown", "administrator", "admin", "user"]
        return author.isEmpty || placeholders.contains(author.lowercased()) ? nil : author
    }
}

/// The bytes of a PDF file, read just far enough to find the encryption dictionary's
/// `/Filter` (ISO 32000-1, 7.2 and 7.3): no object is parsed beyond that.
private struct PDFBytes {
    let buffer: UnsafeRawBufferPointer

    init(_ buffer: UnsafeRawBufferPointer) {
        self.buffer = buffer
    }

    /// The most bytes of one dictionary looked through (an ADEPT license is a few kB).
    static let maxDictionaryBytes = 1 << 20

    var count: Int { buffer.count }

    subscript(index: Int) -> UInt8 { buffer[index] }

    func isWhitespace(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x00, 0x09, 0x0A, 0x0C, 0x0D, 0x20: true
        default: false
        }
    }

    func isDelimiter(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "["),
             UInt8(ascii: "]"), UInt8(ascii: "{"), UInt8(ascii: "}"), UInt8(ascii: "/"), UInt8(ascii: "%"):
            true
        default: false
        }
    }

    /// Part of a name, number or keyword.
    func isRegular(_ byte: UInt8) -> Bool {
        !isWhitespace(byte) && !isDelimiter(byte)
    }

    func matches(_ pattern: [UInt8], at index: Int) -> Bool {
        index >= 0 && index + pattern.count <= count
            && pattern.indices.allSatisfy { buffer[index + $0] == pattern[$0] }
    }

    /// Where `pattern` starts in `range`, the last first, for as long as `body` returns nil;
    /// then what it returned.
    func lastOccurrence<Found>(of pattern: [UInt8], in range: Range<Int>, _ body: (Int) -> Found?) -> Found? {
        guard let first = pattern.first, range.count >= pattern.count else { return nil }
        var index = range.upperBound - pattern.count
        while index >= range.lowerBound {
            if buffer[index] == first, matches(pattern, at: index), let found = body(index) { return found }
            index -= 1
        }
        return nil
    }

    /// The first byte at or after `index` that is neither whitespace nor in a comment.
    func skippingSpace(from index: Int) -> Int {
        var index = index
        while index < count {
            if isWhitespace(buffer[index]) {
                index += 1
            } else if buffer[index] == UInt8(ascii: "%") {
                while index < count, buffer[index] != 0x0A, buffer[index] != 0x0D { index += 1 }
            } else {
                break
            }
        }
        return index
    }

    /// A non-negative integer at `index`, and where it ends.
    func integer(at index: Int) -> (value: Int, end: Int)? {
        var end = index
        var value = 0
        while end < count, end - index < 10, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(buffer[end]) {
            value = value * 10 + Int(buffer[end] - UInt8(ascii: "0"))
            end += 1
        }
        guard end > index, end >= count || !isRegular(buffer[end]) else { return nil }
        return (value, end)
    }

    /// The name at `index` (its "/" there) with its #xx escapes decoded, and where it ends.
    func name(at index: Int) -> (name: String, end: Int)? {
        guard index < count, buffer[index] == UInt8(ascii: "/") else { return nil }
        var end = index + 1
        var bytes: [UInt8] = []
        while end < count, isRegular(buffer[end]) {
            if buffer[end] == UInt8(ascii: "#"), end + 2 < count,
               let value = UInt8(String(decoding: [buffer[end + 1], buffer[end + 2]], as: UTF8.self), radix: 16) {
                bytes.append(value)
                end += 3
            } else {
                bytes.append(buffer[end])
                end += 1
            }
        }
        return (String(decoding: bytes, as: UTF8.self), end)
    }

    /// The handler of the encryption dictionary that the `/Encrypt` value at `index` is
    /// (`<< ... >>`) or refers to (`N G R`).
    func handler(ofEncryptionValueAt index: Int) -> String? {
        let start = skippingSpace(from: index)
        if matches(Array("<<".utf8), at: start) { return filter(ofDictionaryAt: start)?.name }
        guard let number = integer(at: start),
              let generation = integer(at: skippingSpace(from: number.end)) else { return nil }
        let reference = skippingSpace(from: generation.end)
        guard reference < count, buffer[reference] == UInt8(ascii: "R"),
              reference + 1 >= count || !isRegular(buffer[reference + 1]) else { return nil }
        return handler(ofObject: number.value, generation: generation.value)
    }

    /// The handler of object `number`'s dictionary, from its last definition in the file.
    /// Nil for a stream: an encryption dictionary is none.
    func handler(ofObject number: Int, generation: Int) -> String? {
        let header = Array("\(number) \(generation) obj".utf8)
        // Where the last definition's value starts: that one decides, whatever it holds.
        let value = lastOccurrence(of: header, in: 0..<count) { start -> Int? in
            let end = start + header.count
            guard start == 0 || !isRegular(buffer[start - 1]), end >= count || !isRegular(buffer[end]) else { return nil }
            return skippingSpace(from: end)
        }
        guard let value, matches(Array("<<".utf8), at: value), let found = filter(ofDictionaryAt: value) else { return nil }
        return matches(Array("stream".utf8), at: skippingSpace(from: found.dictionaryEnd)) ? nil : found.name
    }

    /// The name the dictionary at `start` (its "<<" there) gives its own `/Filter` key, and
    /// where the dictionary ends. Strings, arrays and dictionaries inside it are stepped over.
    func filter(ofDictionaryAt start: Int) -> (name: String?, dictionaryEnd: Int)? {
        let limit = min(count, start + Self.maxDictionaryBytes)
        var depth = 0
        var arrayDepth = 0
        var filter: String?
        var index = start
        while index < limit {
            let byte = buffer[index]
            switch byte {
            case UInt8(ascii: "("):
                index = endOfLiteralString(at: index, limit: limit)
            case UInt8(ascii: "<"):
                if index + 1 < limit, buffer[index + 1] == UInt8(ascii: "<") {
                    depth += 1
                    index += 2
                } else {
                    while index < limit, buffer[index] != UInt8(ascii: ">") { index += 1 }
                    index += 1
                }
            case UInt8(ascii: ">"):
                if index + 1 < limit, buffer[index + 1] == UInt8(ascii: ">") {
                    depth -= 1
                    index += 2
                    if depth == 0 { return (filter, index) }
                } else {
                    index += 1
                }
            case UInt8(ascii: "["):
                arrayDepth += 1
                index += 1
            case UInt8(ascii: "]"):
                arrayDepth = max(arrayDepth - 1, 0)
                index += 1
            case UInt8(ascii: "%"):
                index = skippingSpace(from: index)
            case UInt8(ascii: "/"):
                guard let key = name(at: index) else { return nil }
                index = key.end
                if depth == 1, arrayDepth == 0, key.name == "Filter", filter == nil,
                   let value = name(at: skippingSpace(from: index)) {
                    filter = value.name
                    index = value.end
                }
            default:
                index += 1
            }
        }
        return nil
    }

    /// Just past the literal string that opens at `index`: parentheses nest, and a backslash
    /// escapes the byte after it.
    func endOfLiteralString(at index: Int, limit: Int) -> Int {
        var index = index + 1
        var depth = 1
        while index < limit, depth > 0 {
            switch buffer[index] {
            case UInt8(ascii: "\\"): index += 1
            case UInt8(ascii: "("): depth += 1
            case UInt8(ascii: ")"): depth -= 1
            default: break
            }
            index += 1
        }
        return index
    }
}
