import Foundation

/// Gives every font in an RTF's font table one family that has bold and italic faces, so the
/// system's reader keeps `\b` and `\i`.
///
/// The reader records bold and italic only as the font it picks, and a font that is
/// installed without those faces (STSong on the Mac, a user's font on the phone) takes them
/// away: `{\b 第一章}` in such a font comes out as plain text. The importer keeps no font
/// families (the reader sets the user's own), so nothing is lost by the change. What the
/// names were needed for stays: each font's number, family class, character set and code
/// page (which decide how `\'hh` bytes are read). Symbol fonts (`\fcharset2`) keep their
/// names, which decide how their characters are read.
///
/// A font that names no character set (or the default one, `\fcharset1`) is given the
/// document's code page (`\ansicpgN`) as its own (`\cpgN`): the reader reads `\'hh` bytes in
/// such a font as Windows-1252 whatever the document declares, so `\ansicpg936` text in it
/// would come out as "µÚÒ»ÕÂ" rather than "第一章", and Shift-JIS text not at all.
enum RTFFontTable {
    /// The family every font gets: on iOS and on the Mac, with bold and italic faces.
    static let family = Array("Helvetica".utf8)
    /// The font table is looked for in the file's first bytes, where RTF puts it.
    static let searchLength = 1 << 20

    /// Control words of a font entry that are kept: the number, the family class, the
    /// character set, the code page and the pitch.
    private static let keptWords: Set<String> = [
        "f", "fnil", "froman", "fswiss", "fmodern", "fscript", "fdecor", "ftech", "fbidi", "fcharset", "cpg", "fprq",
    ]

    /// `data` with its font table rewritten; unchanged when it has none, or none that closes
    /// within `searchLength`.
    static func neutralized(_ data: Data) -> Data {
        let bytes = [UInt8](data.prefix(searchLength))
        let opening = Array(#"{\fonttbl"#.utf8)
        guard let start = firstIndex(of: opening, in: bytes) else { return data }
        let codePage = documentCodePage(in: bytes[..<start])
        var index = start + opening.count
        var depth = 1
        var table: [UInt8] = opening
        var words: [UInt8] = []
        var name: [UInt8] = []
        var isSymbol = false
        /// The entry names a character set other than the default, or a code page.
        var hasEncoding = false

        func finishEntry() {
            guard !words.isEmpty else {
                name = []
                return
            }
            if !hasEncoding, let codePage { words += Array("\\cpg\(codePage)".utf8) }
            let trimmedName = name.drop { $0 == 0x20 }
            table += [UInt8(ascii: "{")] + words + [0x20] + (isSymbol ? Array(trimmedName) : family) + Array(";}".utf8)
            words = []
            name = []
            isSymbol = false
            hasEncoding = false
        }

        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case UInt8(ascii: "{"):
                if depth >= 2 {
                    // A group inside an entry ({\*\panose ...}, {\*\falt ...}): dropped.
                    guard let end = endOfGroup(startingAt: index, in: bytes) else { return data }
                    index = end
                } else {
                    depth += 1
                    index += 1
                }
            case UInt8(ascii: "}"):
                depth -= 1
                index += 1
                if depth == 1 { finishEntry() }
                if depth == 0 {
                    finishEntry()
                    table.append(UInt8(ascii: "}"))
                    var result = Data(data.prefix(start))
                    result.append(contentsOf: table)
                    result.append(data.dropFirst(index))
                    return result
                }
            case UInt8(ascii: "\\"):
                guard index + 1 < bytes.count else { return data }
                let next = bytes[index + 1]
                if isLetter(next) {
                    var end = index + 1
                    while end < bytes.count, isLetter(bytes[end]), end - index <= 32 { end += 1 }
                    let word = String(decoding: bytes[(index + 1)..<end], as: UTF8.self)
                    let parameterStart = end
                    if end < bytes.count, bytes[end] == UInt8(ascii: "-") { end += 1 }
                    while end < bytes.count, (0x30...0x39).contains(bytes[end]), end - parameterStart < 11 { end += 1 }
                    let parameter = String(decoding: bytes[parameterStart..<end], as: UTF8.self)
                    if end < bytes.count, bytes[end] == 0x20 { end += 1 }
                    if keptWords.contains(word) { words += Array("\\\(word)\(parameter)".utf8) }
                    if word == "fcharset", parameter == "2" { isSymbol = true }
                    if (word == "fcharset" && parameter != "1") || word == "cpg" { hasEncoding = true }
                    index = end
                } else if next == UInt8(ascii: "'") {
                    // A byte of the name in the font's code page.
                    let end = min(index + 4, bytes.count)
                    name += bytes[index..<end]
                    index = end
                } else {
                    index += 2
                }
            case UInt8(ascii: ";"):
                finishEntry()
                index += 1
            case 0x0A, 0x0D:
                index += 1
            default:
                name.append(byte)
                index += 1
            }
        }
        return data
    }

    /// The `\ansicpgN` the document's header declares, when it is a code page other than
    /// Windows-1252 (which the reader takes anyway).
    private static func documentCodePage(in header: ArraySlice<UInt8>) -> Int? {
        let word = Array(#"\ansicpg"#.utf8)
        guard let found = firstIndex(of: word, in: Array(header)) else { return nil }
        var index = header.startIndex + found + word.count
        var value = 0
        var digits = 0
        while index < header.endIndex, (0x30...0x39).contains(header[index]), digits < 5 {
            value = value * 10 + Int(header[index] - 0x30)
            digits += 1
            index += 1
        }
        return digits > 0 && value != 1252 && value != 0 ? value : nil
    }

    /// The index just past the `}` that closes the group opening at `start`; nil when it does
    /// not close within the bytes.
    private static func endOfGroup(startingAt start: Int, in bytes: [UInt8]) -> Int? {
        var depth = 0
        var index = start
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "\\"):
                index += 2
                continue
            case UInt8(ascii: "{"):
                depth += 1
            case UInt8(ascii: "}"):
                depth -= 1
                if depth == 0 { return index + 1 }
            default:
                break
            }
            index += 1
        }
        return nil
    }

    private static func firstIndex(of needle: [UInt8], in bytes: [UInt8]) -> Int? {
        guard let first = needle.first, bytes.count >= needle.count else { return nil }
        var index = 0
        while index + needle.count <= bytes.count {
            if bytes[index] == first, bytes[index..<(index + needle.count)].elementsEqual(needle) { return index }
            index += 1
        }
        return nil
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }
}
