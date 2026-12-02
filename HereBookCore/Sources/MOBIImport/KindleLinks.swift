import Foundation

/// The links in KF8 text, in the format's own scheme. Numbers are base 32 with the digits
/// 0-9 and A-V.
///
/// - `kindle:embed:0003?mime=image/jpeg`: the third resource record (1-based) from the
///   book's first resource record.
/// - `kindle:flow:0001?mime=text/css`: flow 1 of the FDST (flow 0 is the text itself).
/// - `kindle:pos:fid:000H:off:0000000000`: an offset into a fragment of the text.
enum KindleLink {
    static let embedPrefix = "kindle:embed:"
    static let flowPrefix = "kindle:flow:"
    static let positionPrefix = "kindle:pos:fid:"

    static func embedNumber(_ href: String) -> Int? {
        guard let rest = dropPrefix(embedPrefix, from: href) else { return nil }
        return base32(rest.prefix { $0 != "?" && $0 != "#" })
    }

    static func flowNumber(_ href: String) -> Int? {
        guard let rest = dropPrefix(flowPrefix, from: href) else { return nil }
        return base32(rest.prefix { $0 != "?" && $0 != "#" })
    }

    /// The `mime` parameter of a link, lowercased; nil when it has none.
    static func mimeType(_ href: String) -> String? {
        guard let query = href.split(separator: "?", maxSplits: 1).dropFirst().first else { return nil }
        for parameter in query.split(separator: "&") where parameter.lowercased().hasPrefix("mime=") {
            return parameter.dropFirst(5).lowercased()
        }
        return nil
    }

    /// The fragment number and the offset into it.
    static func position(_ href: String) -> (fragment: Int, offset: Int)? {
        guard let rest = dropPrefix(positionPrefix, from: href) else { return nil }
        let parts = rest.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[1].lowercased() == "off", let fragment = base32(parts[0]),
              let offset = base32(parts[2].prefix { $0 != "?" && $0 != "#" })
        else { return nil }
        return (fragment, offset)
    }

    /// A base-32 number of at most 12 digits; nil for anything else.
    static func base32(_ digits: Substring) -> Int? {
        guard !digits.isEmpty, digits.count <= 12 else { return nil }
        var value = 0
        for character in digits {
            guard let ascii = character.asciiValue else { return nil }
            let digit: Int
            switch ascii {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = Int(ascii - UInt8(ascii: "0"))
            case UInt8(ascii: "A")...UInt8(ascii: "V"): digit = Int(ascii - UInt8(ascii: "A")) + 10
            case UInt8(ascii: "a")...UInt8(ascii: "v"): digit = Int(ascii - UInt8(ascii: "a")) + 10
            default: return nil
            }
            value = value * 32 + digit
        }
        return value
    }

    private static func dropPrefix(_ prefix: String, from href: String) -> Substring? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix(prefix) else { return nil }
        return trimmed.dropFirst(prefix.count)
    }
}
