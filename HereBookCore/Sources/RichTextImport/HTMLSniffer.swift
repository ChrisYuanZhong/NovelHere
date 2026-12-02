import Foundation

/// Tells an HTML or XHTML file by its first bytes, strictly, so that a TXT book whose first
/// line mentions HTML stays a TXT book.
///
/// After an optional byte order mark, whitespace and comments, the file must start with
/// - `<!DOCTYPE html` (any case), closed by `>`;
/// - an `<html>` start tag whose attributes all have values, closed by `>` and followed by
///   another tag (or the end of the head): `<html is mentioned here>` and `<html> is a tag`
///   are text;
/// - or an XML declaration followed (after whitespace, comments and processing
///   instructions) by either of the above.
enum HTMLSniffer {
    /// Bytes looked at.
    static let length = 4096

    static func matches(_ head: Data) -> Bool {
        var scanner = Scanner(Self.decodedBytes(head.prefix(length)))
        scanner.skipSpaceAndComments()
        if scanner.consume("<?xml"), scanner.isAtSpace {
            guard scanner.skip(past: "?>") else { return false }
            while true {
                scanner.skipSpaceAndComments()
                guard scanner.consume("<?") else { break }
                guard scanner.skip(past: "?>") else { return false }
            }
        }
        if scanner.consumeCaseInsensitive("<!doctype") {
            guard scanner.isAtSpace else { return false }
            scanner.skipSpace()
            guard scanner.consumeCaseInsensitive("html"), scanner.isAtSpace || scanner.peek == UInt8(ascii: ">") else {
                return false
            }
            return scanner.skip(past: ">")
        }
        guard scanner.consumeCaseInsensitive("<html"),
              scanner.isAtSpace || scanner.peek == UInt8(ascii: ">") || scanner.peek == UInt8(ascii: "/"),
              scanner.skipAttributes()
        else { return false }
        scanner.skipSpaceAndComments()
        return scanner.isAtEnd || scanner.peek == UInt8(ascii: "<")
    }

    /// The head as UTF-8 bytes (only its ASCII structure matters): UTF-16 with a byte order
    /// mark is transcoded, a UTF-8 byte order mark dropped.
    private static func decodedBytes(_ head: Data) -> [UInt8] {
        let bytes = [UInt8](head)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return Array(bytes.dropFirst(3)) }
        let littleEndian: Bool
        if bytes.starts(with: [0xFF, 0xFE]) {
            littleEndian = true
        } else if bytes.starts(with: [0xFE, 0xFF]) {
            littleEndian = false
        } else {
            return bytes
        }
        var units: [UInt16] = []
        var index = 2
        while index + 1 < bytes.count {
            let pair = (UInt16(bytes[index]), UInt16(bytes[index + 1]))
            units.append(littleEndian ? pair.0 | pair.1 << 8 : pair.0 << 8 | pair.1)
            index += 2
        }
        return Array(String(decoding: units, as: UTF16.self).utf8)
    }

    private struct Scanner {
        private let bytes: [UInt8]
        private var index = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        var isAtEnd: Bool { index >= bytes.count }
        var peek: UInt8? { index < bytes.count ? bytes[index] : nil }
        var isAtSpace: Bool { peek.map(Self.isSpace) ?? false }

        static func isSpace(_ byte: UInt8) -> Bool {
            byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0C
        }

        mutating func skipSpace() {
            while let byte = peek, Self.isSpace(byte) { index += 1 }
        }

        /// Whitespace and complete comments; an unterminated comment is left in place.
        mutating func skipSpaceAndComments() {
            while true {
                skipSpace()
                let start = index
                guard consume("<!--") else { return }
                guard skip(past: "-->") else {
                    index = start
                    return
                }
            }
        }

        mutating func consume(_ literal: String) -> Bool {
            let literal = Array(literal.utf8)
            guard bytes.count - index >= literal.count, Array(bytes[index..<(index + literal.count)]) == literal else {
                return false
            }
            index += literal.count
            return true
        }

        mutating func consumeCaseInsensitive(_ literal: String) -> Bool {
            let literal = Array(literal.lowercased().utf8)
            guard bytes.count - index >= literal.count else { return false }
            for (offset, byte) in literal.enumerated() where Self.lowercased(bytes[index + offset]) != byte {
                return false
            }
            index += literal.count
            return true
        }

        /// Moves past the next occurrence of `literal`; false, staying put, when there is none.
        mutating func skip(past literal: String) -> Bool {
            let literal = Array(literal.utf8)
            guard let first = literal.first else { return true }
            var position = index
            while position + literal.count <= bytes.count {
                if bytes[position] == first, Array(bytes[position..<(position + literal.count)]) == literal {
                    index = position + literal.count
                    return true
                }
                position += 1
            }
            return false
        }

        /// A start tag's attributes up to and including its `>`: every attribute needs a value.
        mutating func skipAttributes() -> Bool {
            while true {
                skipSpace()
                guard let byte = peek else { return false }
                if byte == UInt8(ascii: ">") {
                    index += 1
                    return true
                }
                if consume("/>") { return true }
                let nameStart = index
                while let byte = peek, Self.isNameByte(byte) { index += 1 }
                guard index > nameStart else { return false }
                skipSpace()
                guard consume("=") else { return false }
                skipSpace()
                guard let quote = peek else { return false }
                if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
                    index += 1
                    while let byte = peek, byte != quote { index += 1 }
                    guard !isAtEnd else { return false }
                    index += 1
                } else {
                    let valueStart = index
                    while let byte = peek, !Self.isSpace(byte), byte != UInt8(ascii: ">") { index += 1 }
                    guard index > valueStart else { return false }
                }
            }
        }

        private static func isNameByte(_ byte: UInt8) -> Bool {
            (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
                || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_") || byte == UInt8(ascii: ":")
                || byte == UInt8(ascii: ".")
        }

        private static func lowercased(_ byte: UInt8) -> UInt8 {
            (0x41...0x5A).contains(byte) ? byte + 0x20 : byte
        }
    }
}
