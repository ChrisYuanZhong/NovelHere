import Foundation

/// The `<binary>` elements of an FB2 document, cut out of its markup before the markup is
/// parsed.
///
/// Binaries (base64 images) are most of an illustrated book's bytes and none of its
/// structure. Left in, each is one text node, and without XML_PARSE_HUGE (which stays off)
/// libxml2 stops the whole parse at a text node over 10 MB, in recover mode too: every
/// binary after the first large one, the cover among them, would be lost. Cut out by a byte
/// scan they never reach the parser, so the markup that does can be held to what an EPUB
/// content document may be (`FB2Book.Limits.maxMarkupBytes`), parsing costing many times
/// the markup's size.
///
/// The scan reads the bytes as XML does: a `<binary` in a comment, a CDATA section, a
/// processing instruction, the DOCTYPE or an attribute value is none. The element may have
/// any namespace prefix. It works on UTF-8 (`FB2Encoding` has made the document UTF-8) and
/// any other ASCII-compatible encoding; every step moves forward, so it ends on any input.
enum FB2Binaries {
    struct Binary: Sendable, Equatable {
        /// The `id` attribute, its character references resolved.
        var id: String
        /// The element's content as in the file: base64, line breaks and all.
        var encoded: Data
    }

    /// The markup without its binaries, and the binaries that have an id and content, in
    /// document order. A binary that is never closed runs to the end of the document.
    static func extract(from data: Data) -> (markup: Data, binaries: [Binary]) {
        let result = data.withUnsafeBytes { bytes in
            var scanner = Scanner(bytes: bytes)
            scanner.run()
            return (scanner.markup, scanner.binaries, scanner.cutAny)
        }
        return result.2 ? (result.0, result.1) : (data, [])
    }

    private struct Scanner {
        let bytes: UnsafeRawBufferPointer
        var markup = Data()
        var binaries: [Binary] = []
        /// Whether any binary was cut out (else `markup` is left empty: the input is it).
        var cutAny = false
        /// Bytes before this are in `markup`, or cut out.
        private var copied = 0

        init(bytes: UnsafeRawBufferPointer) {
            self.bytes = bytes
        }

        private static let lessThan = UInt8(ascii: "<")
        private static let greaterThan = UInt8(ascii: ">")
        private static let slash = UInt8(ascii: "/")
        private static let binaryName = Array("binary".utf8)

        mutating func run() {
            var index = 0
            while let start = find(Self.lessThan, from: index) {
                if matches("<!--", at: start) {
                    index = end(of: "-->", from: start + 4)
                } else if matches("<![CDATA[", at: start) {
                    index = end(of: "]]>", from: start + 9)
                } else if matches("<?", at: start) {
                    index = end(of: "?>", from: start + 2)
                } else if matches("<!", at: start) {
                    index = endOfDeclaration(from: start + 2)
                } else {
                    let tag = endOfTag(from: start + 1)
                    index = tag.end
                    if tag.isClosed, let nameEnd = binaryNameEnd(at: start) {
                        index = cutBinary(from: start, nameEnd: nameEnd, tagEnd: tag.end)
                    }
                }
            }
            if cutAny { appendMarkup(copied..<bytes.count) }
        }

        private mutating func appendMarkup(_ range: Range<Int>) {
            guard !range.isEmpty, let base = bytes.baseAddress else { return }
            markup.append(base.assumingMemoryBound(to: UInt8.self) + range.lowerBound, count: range.count)
        }

        private func data(_ range: Range<Int>) -> Data {
            guard !range.isEmpty, let base = bytes.baseAddress else { return Data() }
            return Data(bytes: base + range.lowerBound, count: range.count)
        }

        /// Cuts out the binary whose start tag spans `start..<tagEnd`; returns where its
        /// element ends.
        private mutating func cutBinary(from start: Int, nameEnd: Int, tagEnd: Int) -> Int {
            let isEmptyElement = bytes[tagEnd - 2] == Self.slash
            var contentEnd = tagEnd, elementEnd = tagEnd
            if !isEmptyElement {
                (contentEnd, elementEnd) = closingTag(named: start + 1..<nameEnd, from: tagEnd)
            }
            if !cutAny {
                cutAny = true
                markup.reserveCapacity(bytes.count / 2)
            }
            appendMarkup(copied..<start)
            copied = elementEnd
            let attributes = nameEnd..<(tagEnd - (isEmptyElement ? 2 : 1))
            if contentEnd > tagEnd, let id = attribute("id", in: attributes), !id.isEmpty {
                binaries.append(Binary(id: id, encoded: data(tagEnd..<contentEnd)))
            }
            return elementEnd
        }

        // MARK: Finding things

        private func find(_ byte: UInt8, from index: Int) -> Int? {
            guard index < bytes.count, let base = bytes.baseAddress,
                  let found = memchr(base + index, Int32(byte), bytes.count - index) else { return nil }
            return base.distance(to: UnsafeRawPointer(found))
        }

        private func matches(_ marker: String, at index: Int) -> Bool {
            var position = index
            for byte in marker.utf8 {
                guard position < bytes.count, bytes[position] == byte else { return false }
                position += 1
            }
            return true
        }

        /// The index after the next `marker` from `index`; the end when there is none.
        private func end(of marker: String, from index: Int) -> Int {
            guard let first = marker.utf8.first else { return index }
            var position = index
            while let found = find(first, from: position) {
                if matches(marker, at: found) { return found + marker.utf8.count }
                position = found + 1
            }
            return bytes.count
        }

        /// The index after a `<!...>` declaration (a DOCTYPE), whose internal subset in
        /// brackets may hold `>`, as may quoted literals and comments.
        private func endOfDeclaration(from index: Int) -> Int {
            var position = index
            var depth = 0
            var quote: UInt8?
            while position < bytes.count {
                let byte = bytes[position]
                if let open = quote {
                    if byte == open { quote = nil }
                } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                    quote = byte
                } else if matches("<!--", at: position) {
                    position = end(of: "-->", from: position + 4)
                    continue
                } else if byte == UInt8(ascii: "[") {
                    depth += 1
                } else if byte == UInt8(ascii: "]") {
                    depth = max(depth - 1, 0)
                } else if byte == Self.greaterThan, depth == 0 {
                    return position + 1
                }
                position += 1
            }
            return bytes.count
        }

        /// The end of a start or end tag: after its `>`, which may stand in quoted attribute
        /// values. A `<` ends it unclosed there: well-formed markup has none in a tag, so a
        /// stray quote costs only its own tag.
        private func endOfTag(from index: Int) -> (end: Int, isClosed: Bool) {
            var position = index
            var quote: UInt8?
            while position < bytes.count {
                let byte = bytes[position]
                if byte == Self.lessThan { return (position, false) }
                if let open = quote {
                    if byte == open { quote = nil }
                } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                    quote = byte
                } else if byte == Self.greaterThan {
                    return (position + 1, true)
                }
                position += 1
            }
            return (bytes.count, false)
        }

        /// Where the name of the start tag at `start` ends, when it is `binary` with or
        /// without a prefix.
        private func binaryNameEnd(at start: Int) -> Int? {
            var position = start + 1
            while position < bytes.count, !Self.endsName(bytes[position]) { position += 1 }
            let name = bytes[(start + 1)..<position]
            guard name.count >= Self.binaryName.count, name.suffix(Self.binaryName.count).elementsEqual(Self.binaryName)
            else { return nil }
            if name.count > Self.binaryName.count {
                // A prefix: "fb:binary".
                guard name.count > Self.binaryName.count + 1,
                      name[name.endIndex - Self.binaryName.count - 1] == UInt8(ascii: ":") else { return nil }
            }
            return position
        }

        /// The content's end and the element's end: the start of the end tag `</name>` and
        /// the index after it; the end of the document for both when there is none.
        private func closingTag(named name: Range<Int>, from index: Int) -> (content: Int, element: Int) {
            var position = index
            while let found = find(Self.lessThan, from: position) {
                position = found + 1
                guard found + 1 < bytes.count, bytes[found + 1] == Self.slash else { continue }
                var cursor = found + 2
                guard cursor + name.count <= bytes.count,
                      bytes[cursor..<(cursor + name.count)].elementsEqual(bytes[name]) else { continue }
                cursor += name.count
                while cursor < bytes.count, Self.isSpace(bytes[cursor]) { cursor += 1 }
                guard cursor < bytes.count, bytes[cursor] == Self.greaterThan else { continue }
                return (found, cursor + 1)
            }
            return (bytes.count, bytes.count)
        }

        // MARK: Attributes

        /// The value of the unprefixed attribute `wanted` among a start tag's attributes.
        private func attribute(_ wanted: String, in range: Range<Int>) -> String? {
            let wantedBytes = Array(wanted.utf8)
            var position = range.lowerBound
            while position < range.upperBound {
                while position < range.upperBound, Self.isSpace(bytes[position]) { position += 1 }
                let nameStart = position
                while position < range.upperBound, !Self.isSpace(bytes[position]), bytes[position] != UInt8(ascii: "=") {
                    position += 1
                }
                let name = bytes[nameStart..<position]
                while position < range.upperBound, Self.isSpace(bytes[position]) { position += 1 }
                guard position < range.upperBound, bytes[position] == UInt8(ascii: "=") else {
                    // A name without a value: skip it (and any stray byte).
                    if position == nameStart { position += 1 }
                    continue
                }
                position += 1
                while position < range.upperBound, Self.isSpace(bytes[position]) { position += 1 }
                guard position < range.upperBound else { break }
                let valueStart: Int, valueEnd: Int
                let quote = bytes[position]
                if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
                    valueStart = position + 1
                    position = valueStart
                    while position < range.upperBound, bytes[position] != quote { position += 1 }
                    valueEnd = position
                    position += 1
                } else {
                    valueStart = position
                    while position < range.upperBound, !Self.isSpace(bytes[position]) { position += 1 }
                    valueEnd = position
                }
                if name.elementsEqual(wantedBytes) {
                    return Self.resolvingReferences(String(decoding: bytes[valueStart..<valueEnd], as: UTF8.self))
                }
            }
            return nil
        }

        /// An attribute value as the parser hands it out: the predefined entities and
        /// character references resolved, white space characters made spaces.
        static func resolvingReferences(_ value: String) -> String {
            let spaced = value.contains(where: { $0 == "\t" || $0 == "\n" || $0 == "\r" })
                ? String(value.map { $0 == "\t" || $0 == "\n" || $0 == "\r" ? " " : $0 }) : value
            guard spaced.contains("&") else { return spaced }
            var result = ""
            var rest = spaced[...]
            while let ampersand = rest.firstIndex(of: "&") {
                result += rest[..<ampersand]
                rest = rest[ampersand...]
                guard let semicolon = rest.prefix(12).firstIndex(of: ";") else {
                    result += "&"
                    rest = rest.dropFirst()
                    continue
                }
                let name = rest[rest.index(after: rest.startIndex)..<semicolon]
                if let resolved = Self.resolve(reference: name) {
                    result += resolved
                } else {
                    result += rest[...semicolon]
                }
                rest = rest[rest.index(after: semicolon)...]
            }
            return result + rest
        }

        private static func resolve(reference name: Substring) -> String? {
            switch name {
            case "amp": return "&"
            case "lt": return "<"
            case "gt": return ">"
            case "quot": return "\""
            case "apos": return "'"
            default:
                guard name.hasPrefix("#") else { return nil }
                let digits = name.dropFirst()
                let value = digits.first == "x" || digits.first == "X"
                    ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
                return value.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            }
        }

        private static func endsName(_ byte: UInt8) -> Bool {
            isSpace(byte) || byte == greaterThan || byte == slash || byte == lessThan
        }

        private static func isSpace(_ byte: UInt8) -> Bool {
            byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
        }
    }
}
