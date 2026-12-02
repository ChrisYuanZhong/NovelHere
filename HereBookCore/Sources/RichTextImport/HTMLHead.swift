import CoreModel
import EPUBImport
import Foundation

/// What an HTML file says about itself before its body: the title (`<title>`), the author
/// (`<meta name="author">`) and the language (`<html lang>` or `xml:lang`).
///
/// Only the start of the file, up to `<body`, is parsed, with the lenient HTML parser: it
/// knows that `<meta>` and `<link>` have no end tag, where the XML parser the converter tries
/// first may nest the title inside an unclosed `<meta>` and miss it.
struct HTMLHead {
    /// Bytes of the file looked at, at most.
    static let maxLength = 64 << 10

    var title: String?
    var author: String?
    var language: String?

    init(_ data: Data) {
        guard let root = LXDocument.parseHTML(Data(Self.headText(data).utf8))?.root else { return }
        let html = root.name == "html" ? root : root.firstDescendant(named: "html") ?? root
        if let element = html.firstDescendant(named: "title") {
            let line = TextNormalizer.normalizeLine(element.textContent)
            if !line.isEmpty { title = line }
        }
        if let lang = html.attribute("lang") ?? html.attribute("lang", prefix: "xml") {
            let tag = lang.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tag.isEmpty, tag.count <= 35 { language = tag }
        }
        for meta in html.descendants(named: "meta") where meta.attribute("name")?.lowercased() == "author" {
            let name = TextNormalizer.normalizeLine(meta.attribute("content") ?? "")
            if !name.isEmpty {
                author = name
                break
            }
        }
    }

    /// The head as text: up to `<body` (or `maxLength` bytes, cut after the last `>`), decoded
    /// as the converter decodes the whole file (`ContentConverter`), so the title reads as the
    /// text does: UTF-16 with a byte order mark, UTF-8, the encoding the XML declaration or a
    /// meta element's charset names, else Big5 when `TextEncodings.detectChinese` takes the
    /// file for Big5, else GB18030.
    static func headText(_ data: Data) -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            // The byte order mark tells the decoder the byte order.
            let units = data.prefix(maxLength * 2)
            let decoded = String(data: units.count % 2 == 0 ? units : units.dropLast(), encoding: .utf16) ?? ""
            if let body = decoded.range(of: "<body", options: .caseInsensitive) { return String(decoded[..<body.lowerBound]) }
            return decoded
        }
        var bytes = [UInt8](data.prefix(maxLength))
        if let body = firstIndex(of: Array("<body".utf8), in: bytes) {
            bytes.removeSubrange(body...)
        } else if let close = bytes.lastIndex(of: UInt8(ascii: ">")) {
            bytes.removeSubrange((close + 1)...)
        }
        let head = Data(bytes)
        if let text = String(data: head, encoding: .utf8) { return text }
        let ascii = String(decoding: head, as: UTF8.self)
        let declarations = [
            #"^\s*<\?xml[^>]*\bencoding\s*=\s*["']\s*([A-Za-z0-9_.:\-]+)"#,
            #"charset\s*=\s*["']?\s*([A-Za-z0-9_.:\-]+)"#,
        ]
        for pattern in declarations {
            guard let range = ascii.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { continue }
            let name = ascii[range].split(whereSeparator: { "=\"' ".contains($0) }).last.map(String.init) ?? ""
            if let encoding = TextEncodings.encoding(ianaName: name), let text = String(data: head, encoding: encoding) {
                return text
            }
        }
        // Nothing declared (or nothing that reads it): as the converter tells Big5 from GB18030.
        let candidates = TextEncodings.detectChinese(data) == TextEncodings.big5HKSCS
            ? [TextEncodings.big5, TextEncodings.big5HKSCS, TextEncodings.gb18030]
            : [TextEncodings.gb18030]
        for candidate in candidates {
            if let text = String(data: head, encoding: candidate) { return text }
        }
        return ascii
    }

    /// The first occurrence of `needle` (ASCII, any case) in `bytes`.
    private static func firstIndex(of needle: [UInt8], in bytes: [UInt8]) -> Int? {
        guard !needle.isEmpty, bytes.count >= needle.count else { return nil }
        func lowered(_ byte: UInt8) -> UInt8 { (0x41...0x5A).contains(byte) ? byte + 0x20 : byte }
        for start in 0...(bytes.count - needle.count) {
            var matches = true
            for offset in needle.indices where lowered(bytes[start + offset]) != needle[offset] {
                matches = false
                break
            }
            if matches { return start }
        }
        return nil
    }
}
