import CoreModel
import Foundation

/// What the system's RTF reader is given: the file's RTF, from its `{\rtf`, with the closing
/// braces a cut-off file lacks.
enum RTFInput {
    private static let signature = Array(#"{\rtf"#.utf8)

    /// After an optional UTF-8 byte order mark and ASCII whitespace, the head starts with `{\rtf`.
    static func matches(_ head: Data) -> Bool {
        signatureOffset(in: head) != nil
    }

    /// Where `{\rtf` starts; nil when the bytes are no RTF.
    static func signatureOffset(in data: Data) -> Int? {
        data.withUnsafeBytes { raw -> Int? in
            let bytes = raw.bindMemory(to: UInt8.self)
            var index = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D, 0x0C].contains(bytes[index]) { index += 1 }
            guard bytes.count - index >= signature.count,
                  Array(bytes[index..<(index + signature.count)]) == signature
            else { return nil }
            return index
        }
    }

    /// Deepest nesting of groups read. Real documents nest a few dozen levels; the system's
    /// reader spends about 70 bytes on each level (measured: 33 million levels, 66 MB of
    /// braces, peaked at 2.4 GB), so deeper files are refused before it is given them.
    static let maxDepth = 10_000

    /// The RTF the reader is given; nil when the bytes are no RTF.
    ///
    /// The fonts are given a family with bold and italic faces (`RTFFontTable`). The system's
    /// reader refuses a file whose groups are not all closed, which is what a download or
    /// copy cut short leaves: the missing braces are added, so the text up to the cut is
    /// kept. Braces are counted as RTF writes them: `\{`, `\}` and `\\` are text, and the
    /// bytes of `\binN` are skipped. Whatever follows the closing brace is left to the
    /// reader, which ignores it.
    /// - Throws: `BookImportError.malformed` when groups nest deeper than `maxDepth`.
    static func prepared(_ data: Data) throws -> Data? {
        guard let start = signatureOffset(in: data) else { return nil }
        var body = RTFFontTable.neutralized(start == 0 ? data : data.subdata(in: data.startIndex + start..<data.endIndex))
        let depth = body.withUnsafeBytes { openGroups(in: $0.bindMemory(to: UInt8.self)) }
        guard depth <= maxDepth else { throw BookImportError.malformed("groups nested more than \(maxDepth) deep") }
        if depth > 0 {
            body.append(contentsOf: [UInt8](repeating: UInt8(ascii: "}"), count: depth))
        }
        return body
    }

    /// Groups still open at the end of the bytes; 0 once the outermost group has closed. The
    /// count stops as soon as it is deeper than `limit` (and returns that depth).
    static func openGroups(in bytes: UnsafeBufferPointer<UInt8>, limit: Int = maxDepth) -> Int {
        var depth = 0
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            switch byte {
            case UInt8(ascii: "{"):
                depth += 1
                if depth > limit { return depth }
            case UInt8(ascii: "}"):
                depth -= 1
                if depth <= 0 { return 0 }
            case UInt8(ascii: "\\"):
                guard index < bytes.count else { return depth }
                guard isLetter(bytes[index]) else {
                    index += 1   // a control symbol: \{ \} \\ \' and the like
                    continue
                }
                var word: [UInt8] = []
                while index < bytes.count, isLetter(bytes[index]), word.count < 32 {
                    word.append(bytes[index])
                    index += 1
                }
                var parameter = 0
                var digits = 0
                if index < bytes.count, bytes[index] == UInt8(ascii: "-") { index += 1 }
                while index < bytes.count, (0x30...0x39).contains(bytes[index]), digits < 10 {
                    parameter = parameter * 10 + Int(bytes[index] - 0x30)
                    digits += 1
                    index += 1
                }
                if index < bytes.count, bytes[index] == 0x20 { index += 1 }
                if word == Array("bin".utf8), parameter > 0 {
                    index += min(parameter, bytes.count - index)
                }
            default:
                break
            }
        }
        return depth
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }
}
