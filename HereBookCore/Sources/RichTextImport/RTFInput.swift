import CoreModel
import Foundation

/// What the system's RTF reader is given: the file's RTF, from its `{\rtf`, with the closing
/// braces a cut-off file lacks and its notes taken out of the text (`RTFNotes`).
enum RTFInput {
    /// The RTF for the reader, and the notes taken out of it (in the order of their markers).
    struct Prepared {
        var rtf: Data
        var notes: [RTFNotes.Note]
    }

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
    /// reader, which ignores it. Then the footnotes and endnotes, which the reader would drop,
    /// are taken out of the text and set at its end, each with a marker (`RTFNotes`).
    /// - Throws: `BookImportError.malformed` when groups nest deeper than `maxDepth`.
    static func prepared(_ data: Data) throws -> Prepared? {
        guard let start = signatureOffset(in: data) else { return nil }
        var body = RTFFontTable.neutralized(start == 0 ? data : data.subdata(in: data.startIndex + start..<data.endIndex))
        let depth = body.withUnsafeBytes { openGroups(in: $0.bindMemory(to: UInt8.self)) }
        guard depth <= maxDepth else { throw BookImportError.malformed("groups nested more than \(maxDepth) deep") }
        if depth > 0 {
            // A cut inside a control symbol (after "\", "\'" or "\'h") would take the first
            // added brace into it: the control goes.
            if let cut = body.withUnsafeBytes({ incompleteControlAtEnd(in: $0.bindMemory(to: UInt8.self)) }) {
                body.removeSubrange(body.startIndex + cut..<body.endIndex)
            }
            body.append(contentsOf: [UInt8](repeating: UInt8(ascii: "}"), count: depth))
        }
        if let extracted = RTFNotes.extract(from: body) { return Prepared(rtf: extracted.rtf, notes: extracted.notes) }
        return Prepared(rtf: body, notes: [])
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
                index = control(at: index, in: bytes).end
            default:
                break
            }
        }
        return depth
    }

    /// Where the control symbol the bytes end inside starts (its backslash): a backslash that
    /// is the last byte, or `\'` with fewer than its two hex digits after it; nil for none.
    static func incompleteControlAtEnd(in bytes: UnsafeBufferPointer<UInt8>) -> Int? {
        var index = 0
        while index < bytes.count {
            guard bytes[index] == UInt8(ascii: "\\") else {
                index += 1
                continue
            }
            let control = control(at: index + 1, in: bytes)
            if index + 1 == bytes.count || (control.symbol == UInt8(ascii: "'") && bytes.count - control.end < 2) {
                return index
            }
            index = control.end
        }
        return nil
    }

    /// A control word or control symbol, as `control(at:in:)` reads it.
    struct Control {
        /// The word's letters; empty for a control symbol (`\{`, `\'`, ...) or a backslash
        /// at the end of the bytes.
        var word: Range<Int>
        /// The symbol's character, for a control symbol.
        var symbol: UInt8?
        /// The parameter's digits, without its sign; 0 when it has none.
        var parameter: Int
        /// Where what follows starts: after the delimiting space, and after the data of `\binN`.
        var end: Int
    }

    /// The control word or symbol whose backslash is just before `start`. A word is at most 32
    /// letters and its parameter at most 10 digits; `\binN` (N > 0) takes its N bytes of
    /// data with it. Every reader of the bytes here tokenizes alike, so they agree on where
    /// groups open and close.
    static func control(at start: Int, in bytes: UnsafeBufferPointer<UInt8>) -> Control {
        guard start < bytes.count else { return Control(word: start..<start, symbol: nil, parameter: 0, end: start) }
        guard isLetter(bytes[start]) else {
            // A control symbol: \{ \} \\ \' and the like.
            return Control(word: start..<start, symbol: bytes[start], parameter: 0, end: start + 1)
        }
        var index = start
        while index < bytes.count, isLetter(bytes[index]), index - start < 32 { index += 1 }
        let word = start..<index
        var parameter = 0
        var digits = 0
        if index < bytes.count, bytes[index] == UInt8(ascii: "-") { index += 1 }
        while index < bytes.count, (0x30...0x39).contains(bytes[index]), digits < 10 {
            parameter = parameter * 10 + Int(bytes[index] - 0x30)
            digits += 1
            index += 1
        }
        if index < bytes.count, bytes[index] == 0x20 { index += 1 }
        if parameter > 0, isWord(word, "bin", in: bytes) {
            index += min(parameter, bytes.count - index)
        }
        return Control(word: word, symbol: nil, parameter: parameter, end: index)
    }

    /// The letters at `word` are `name`.
    static func isWord(_ word: Range<Int>, _ name: StaticString, in bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard word.count == name.utf8CodeUnitCount else { return false }
        return name.withUTF8Buffer { name in
            var index = 0
            while index < name.count {
                if bytes[word.lowerBound + index] != name[index] { return false }
                index += 1
            }
            return true
        }
    }

    static func isLetter(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }
}
