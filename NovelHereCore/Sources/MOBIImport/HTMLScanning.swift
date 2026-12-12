import CoreModel
import Foundation

/// A light scanner over a book's HTML bytes, for what must happen before the HTML is parsed:
/// finding MOBI 6 page breaks, images and `filepos` links, and putting anchors at byte
/// offsets. It knows tags, quoted attribute values and comments, nothing more; the HTML is
/// parsed properly by the EPUB converter afterwards.
///
/// Every scan is linear: a tag that has no `>` before the next `<` is text, and a quoted
/// value longer than `maxQuotedLength` is not taken for one.
enum HTMLScanner {
    static let maxQuotedLength = 4096
    /// How far `insertionPoint` looks back for the start of a tag an offset may be inside,
    /// and ahead for its end: no real tag is anywhere near this long.
    static let maxTagLength = 8192

    private static let lessThan = UInt8(ascii: "<")
    private static let greaterThan = UInt8(ascii: ">")

    /// A tag's name, lowercased, with a leading "/" for an end tag; empty for a comment or
    /// declaration.
    static func name(ofTagAt range: Range<Int>, in bytes: [UInt8]) -> [UInt8] {
        var index = range.lowerBound + 1
        var name: [UInt8] = []
        if index < range.upperBound, bytes[index] == UInt8(ascii: "/") {
            name.append(UInt8(ascii: "/"))
            index += 1
        }
        while index < range.upperBound, isNameByte(bytes[index]), name.count < 64 {
            name.append(lowercased(bytes[index]))
            index += 1
        }
        return name
    }

    /// Calls `body` with the range of every tag, comment and declaration in `range`, in order.
    static func forEachTag(in bytes: [UInt8], range: Range<Int>, _ body: (Range<Int>) -> Void) {
        var index = range.lowerBound
        let end = range.upperBound
        while index < end {
            guard let start = bytes[index..<end].firstIndex(of: lessThan) else { return }
            if hasPrefix("<!--", in: bytes, at: start, end: end) {
                guard let close = find("-->", in: bytes, from: start + 4, end: end) else { return }
                body(start..<(close + 3))
                index = close + 3
                continue
            }
            switch tagEnd(in: bytes, from: start, end: end) {
            case .end(let tagEnd):
                body(start..<tagEnd)
                index = tagEnd
            case .text(let next):
                index = next
            }
        }
    }

    enum TagEnd: Equatable {
        /// The tag ends just before this index.
        case end(Int)
        /// No tag starts here; scanning goes on at this index.
        case text(Int)
    }

    /// Where the tag that starts at `start` (a "<") ends.
    static func tagEnd(in bytes: [UInt8], from start: Int, end: Int) -> TagEnd {
        // "<" followed by anything but a name, "/", "!" or "?" is text, as browsers read it.
        guard start + 1 < end else { return .text(end) }
        let next = bytes[start + 1]
        guard isNameStart(next) || next == UInt8(ascii: "/") || next == UInt8(ascii: "!") || next == UInt8(ascii: "?") else {
            return .text(start + 1)
        }
        var index = start + 1
        var afterEquals = false
        while index < end {
            let byte = bytes[index]
            switch byte {
            case greaterThan:
                return .end(index + 1)
            case lessThan:
                return .text(index)
            case UInt8(ascii: "="):
                afterEquals = true
            case UInt8(ascii: "\""), UInt8(ascii: "'"):
                if afterEquals, let close = bytes[(index + 1)..<min(end, index + 1 + maxQuotedLength)].firstIndex(of: byte) {
                    index = close
                }
                afterEquals = false
            case 0x20, 0x09, 0x0A, 0x0D, 0x0C:
                break
            default:
                afterEquals = false
            }
            index += 1
        }
        return .text(end)
    }

    /// The tag's attributes: names lowercased, values as written (quotes removed).
    static func attributes(ofTagAt range: Range<Int>, in bytes: [UInt8]) -> [(name: [UInt8], value: ArraySlice<UInt8>)] {
        var result: [(name: [UInt8], value: ArraySlice<UInt8>)] = []
        var index = range.lowerBound + 1
        let end = max(range.upperBound - 1, index)   // before ">"
        // Past the tag name.
        while index < end, !isSpace(bytes[index]) { index += 1 }
        while index < end, result.count < 64 {
            while index < end, isSpace(bytes[index]) || bytes[index] == UInt8(ascii: "/") { index += 1 }
            let nameStart = index
            while index < end, !isSpace(bytes[index]), bytes[index] != UInt8(ascii: "="), bytes[index] != UInt8(ascii: "/") {
                index += 1
            }
            let name = bytes[nameStart..<index].map(lowercased)
            while index < end, isSpace(bytes[index]) { index += 1 }
            var value: ArraySlice<UInt8> = []
            if index < end, bytes[index] == UInt8(ascii: "=") {
                index += 1
                while index < end, isSpace(bytes[index]) { index += 1 }
                if index < end, bytes[index] == UInt8(ascii: "\"") || bytes[index] == UInt8(ascii: "'") {
                    let quote = bytes[index]
                    let close = bytes[(index + 1)..<end].firstIndex(of: quote) ?? end
                    value = bytes[(index + 1)..<close]
                    index = min(close + 1, end)
                } else {
                    let valueStart = index
                    while index < end, !isSpace(bytes[index]) { index += 1 }
                    value = bytes[valueStart..<index]
                }
            }
            if !name.isEmpty { result.append((name, value)) }
            if index == nameStart { index += 1 }
        }
        return result
    }

    static func attribute(_ name: String, ofTagAt range: Range<Int>, in bytes: [UInt8]) -> ArraySlice<UInt8>? {
        let wanted = Array(name.utf8)
        return attributes(ofTagAt: range, in: bytes).first { $0.name == wanted }?.value
    }

    /// Where an anchor for byte `offset` can go: not inside a tag (before it instead), not
    /// inside a UTF-8 sequence or a character reference (before it), and inside `bounds`.
    ///
    /// - Parameter encoding: the text's. Only UTF-8 has sequences to step back over: in
    ///   Windows-1252 every byte is a character, curly quotes and dashes (0x80...0xBF)
    ///   included.
    static func insertionPoint(
        in bytes: [UInt8], at offset: Int, within bounds: Range<Int>, encoding: MOBITextEncoding
    ) -> Int {
        var point = min(max(offset, bounds.lowerBound), bounds.upperBound)
        var index = point - 1
        let stop = max(bounds.lowerBound, point - maxTagLength)
        let scanEnd = min(bounds.upperBound, point + maxTagLength)
        while index >= stop {
            if bytes[index] == greaterThan { break }
            if bytes[index] == lessThan {
                if case .end(let tagEnd) = tagEnd(in: bytes, from: index, end: scanEnd), tagEnd > point {
                    point = index
                }
                break
            }
            index -= 1
        }
        // Back over continuation bytes to the byte that starts their character, never onto
        // an ASCII byte (a stray continuation byte after a tag's ">" stays where it is).
        var steps = 0
        while encoding == .utf8, point > bounds.lowerBound, point < bytes.count, bytes[point] & 0xC0 == 0x80,
              bytes[point - 1] >= 0x80, steps < 3 {
            point -= 1
            steps += 1
        }
        // A character reference is at most a dozen bytes ("&#x10FFFF;", "&thetasym;").
        index = point - 1
        while index >= max(bounds.lowerBound, point - 12) {
            let byte = bytes[index]
            if byte == UInt8(ascii: "&") {
                point = index
                break
            }
            if byte == UInt8(ascii: ";") || isSpace(byte) || byte == lessThan || byte == greaterThan { break }
            index -= 1
        }
        return point
    }

    /// The range between the end of the `<body>` start tag and the start of the last
    /// `</body>`; the whole document when it has neither.
    static func bodyContent(of bytes: [UInt8]) -> Range<Int> {
        var start = 0
        if let open = find("<body", in: bytes, from: 0, end: bytes.count),
           case .end(let tagEnd) = tagEnd(in: bytes, from: open, end: bytes.count) {
            start = tagEnd
        }
        var end = bytes.count
        var index = bytes.count - 7
        while index >= start {
            if bytes[index] == lessThan, hasPrefix("</body", in: bytes, at: index, end: bytes.count) {
                end = index
                break
            }
            index -= 1
        }
        return start..<max(start, end)
    }

    /// `<a id="…"></a>`: what the converter records as an anchor wherever it stands.
    static func anchorElement(id: String) -> [UInt8] {
        Array("<a id=\"\(id)\"></a>".utf8)
    }

    /// Text of an HTML fragment with its tags removed and the common character references
    /// decoded, as one line (link labels in a table of contents page).
    static func plainText(_ bytes: ArraySlice<UInt8>, encoding: MOBITextEncoding) -> String {
        var text: [UInt8] = []
        var inTag = false
        for byte in bytes {
            if byte == lessThan {
                inTag = true
            } else if byte == greaterThan {
                inTag = false
            } else if !inTag {
                text.append(byte)
            }
        }
        return TextNormalizer.normalizeLine(decodingReferences(encoding.string(text)))
    }

    static func decodingReferences(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var rest = Substring(text)
        while let ampersand = rest.firstIndex(of: "&") {
            result += rest[..<ampersand]
            rest = rest[ampersand...]
            guard let semicolon = rest.prefix(12).firstIndex(of: ";") else {
                result += "&"
                rest = rest.dropFirst()
                continue
            }
            let name = rest[rest.index(after: rest.startIndex)..<semicolon]
            if let character = character(forReference: name) {
                result.append(character)
                rest = rest[rest.index(after: semicolon)...]
            } else {
                result += "&"
                rest = rest.dropFirst()
            }
        }
        return result + rest
    }

    private static func character(forReference name: Substring) -> Character? {
        switch name {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return "\u{00A0}"
        default:
            guard name.hasPrefix("#") else { return nil }
            let digits = name.dropFirst()
            let value = digits.first == "x" || digits.first == "X"
                ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
            return value.flatMap(Unicode.Scalar.init).map(Character.init)
        }
    }

    static func hasPrefix(_ prefix: String, in bytes: [UInt8], at index: Int, end: Int) -> Bool {
        let wanted = Array(prefix.utf8)
        guard index >= 0, index + wanted.count <= end else { return false }
        for offset in 0..<wanted.count where lowercased(bytes[index + offset]) != wanted[offset] { return false }
        return true
    }

    /// The first index of the ASCII `needle` (matched without regard to case) in
    /// `bytes[from..<end]`.
    static func find(_ needle: String, in bytes: [UInt8], from: Int, end: Int) -> Int? {
        let wanted = Array(needle.utf8)
        guard let first = wanted.first, from >= 0 else { return nil }
        var index = from
        while index + wanted.count <= end {
            guard let candidate = bytes[index..<(end - wanted.count + 1)].firstIndex(where: { lowercased($0) == first }) else {
                return nil
            }
            if hasPrefix(needle, in: bytes, at: candidate, end: end) { return candidate }
            index = candidate + 1
        }
        return nil
    }

    static func lowercased(_ byte: UInt8) -> UInt8 {
        (0x41...0x5A).contains(byte) ? byte + 0x20 : byte
    }

    static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0C
    }

    private static func isNameStart(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        isNameStart(byte) || (0x30...0x39).contains(byte) || byte == UInt8(ascii: ":") || byte == UInt8(ascii: "-")
            || byte == UInt8(ascii: "_") || byte == UInt8(ascii: ".")
    }
}
