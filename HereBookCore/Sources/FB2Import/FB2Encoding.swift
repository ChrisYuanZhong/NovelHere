import CoreModel
import Foundation

/// Hands the XML parser bytes it will read correctly.
///
/// Russian FB2 files are as often windows-1251 (or KOI8-R) as UTF-8, and say so in the XML
/// declaration. libxml2 can convert those itself, but stops at the first byte the encoding
/// does not define (0x98 in windows-1251), and in recover mode that silently loses the rest
/// of the book. So an encoding Foundation knows is converted here, damaged bytes becoming
/// U+FFFD, and the declaration rewritten to say UTF-8; UTF-8 with damaged bytes is repaired
/// the same way. UTF-16 is converted too: libxml2 reads it, but the HTML entity names books
/// use (`&laquo;`, `&mdash;`) are declared for it only in an ASCII-compatible document
/// (`LXDocument.parseXML`), and the binaries are cut out by a byte scan (`FB2Binaries`).
/// Wider encodings and those Foundation does not know are passed through.
enum FB2Encoding {
    /// Bytes of the head searched for the XML declaration.
    static let declarationSearchLength = 1024

    static func utf8Document(_ data: Data) -> Data {
        if let encoding = utf16Encoding(of: data) {
            guard var text = String(data: data, encoding: encoding) ?? lossyText(data, in: encoding) else { return data }
            if text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
            return Data(declaringUTF8(text).utf8)
        }
        if data.prefix(4).contains(0) { return data }
        guard let declared = declaredEncodingName(in: data), !isUTF8Name(declared) else {
            return repairedUTF8(data)
        }
        // A UTF-8 byte-order mark wins over a stale declaration (a file saved again as UTF-8),
        // and bytes with no zero in their head are no 16- or 32-bit encoding: both are UTF-8.
        let hasUTF8Mark = data.starts(with: [0xEF, 0xBB, 0xBF])
        if hasUTF8Mark || isWideName(declared) {
            let text = String(decoding: hasUTF8Mark ? data.dropFirst(3) : data[...], as: UTF8.self)
            return Data(declaringUTF8(text).utf8)
        }
        guard let encoding = TextEncodings.encoding(ianaName: declared) else { return data }
        guard let text = String(data: data, encoding: encoding) ?? lossyText(data, in: encoding) else { return data }
        return Data(declaringUTF8(text).utf8)
    }

    /// UTF-16 told by its byte-order mark, or without one by the zero bytes of its first two
    /// ASCII characters ("<?"); nil for anything else (UTF-32 among it).
    static func utf16Encoding(of data: Data) -> String.Encoding? {
        let head = Array(data.prefix(4))
        if head.starts(with: [0xFF, 0xFE]) { return head.count == 4 && head[2] == 0 && head[3] == 0 ? nil : .utf16 }
        if head.starts(with: [0xFE, 0xFF]) { return .utf16 }
        guard head.count == 4 else { return nil }
        if head[0] != 0, head[1] == 0, head[2] != 0, head[3] == 0 { return .utf16LittleEndian }
        if head[0] == 0, head[1] != 0, head[2] == 0, head[3] != 0 { return .utf16BigEndian }
        return nil
    }

    /// The `encoding` of the XML declaration, as written; nil without one.
    static func declaredEncodingName(in data: Data) -> String? {
        var start = data.startIndex
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { start += 3 }
        let head = String(decoding: data[start..<min(start + declarationSearchLength, data.endIndex)], as: UTF8.self)
        guard let declaration = head.range(of: #"^\s*<\?xml[^>]*?\?>"#, options: .regularExpression),
              let attribute = head[declaration].range(
                of: #"\bencoding\s*=\s*["'][A-Za-z0-9._:\-]+["']"#, options: .regularExpression)
        else { return nil }
        let value = head[attribute].split(whereSeparator: { $0 == "\"" || $0 == "'" }).dropFirst().first
        return value.map(String.init)
    }

    private static func isUTF8Name(_ name: String) -> Bool {
        ["utf-8", "utf8"].contains(name.lowercased())
    }

    /// A 16- or 32-bit encoding's name.
    private static func isWideName(_ name: String) -> Bool {
        let name = name.lowercased()
        return ["utf-16", "utf16", "ucs-2", "ucs2", "utf-32", "utf32", "ucs-4", "ucs4"].contains { name.hasPrefix($0) }
    }

    /// Valid UTF-8 as it is; otherwise every damaged byte becomes U+FFFD, so the parser does
    /// not stop there.
    private static func repairedUTF8(_ data: Data) -> Data {
        if String(data: data, encoding: .utf8) != nil { return data }
        return Data(String(decoding: data, as: UTF8.self).utf8)
    }

    /// The text in `encoding` with damaged bytes replaced; nil when it cannot be read so.
    private static func lossyText(_ data: Data, in encoding: String.Encoding) -> String? {
        var converted: NSString?
        let found = NSString.stringEncoding(
            for: data,
            encodingOptions: [
                .suggestedEncodingsKey: [encoding.rawValue], .useOnlySuggestedEncodingsKey: true, .allowLossyKey: true,
            ],
            convertedString: &converted, usedLossyConversion: nil)
        return found != 0 ? converted as String? : nil
    }

    /// The text with its XML declaration's encoding set to UTF-8, which it now is.
    private static func declaringUTF8(_ text: String) -> String {
        let head = text.prefix(declarationSearchLength)
        guard let declaration = head.range(of: #"^\s*<\?xml[^>]*?\?>"#, options: .regularExpression),
              let attribute = head[declaration].range(
                of: #"\bencoding\s*=\s*["'][A-Za-z0-9._:\-]+["']"#, options: .regularExpression)
        else { return text }
        var result = text
        result.replaceSubrange(attribute, with: "encoding=\"UTF-8\"")
        return result
    }
}
