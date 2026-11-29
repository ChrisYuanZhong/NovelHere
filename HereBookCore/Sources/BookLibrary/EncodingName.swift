import CoreFoundation
import Foundation

/// IANA charset names of TXT encodings: what `BookRecord.sourceEncoding` stores, so that a
/// re-import of the stored source decodes it the way the import did.
enum EncodingName {
    /// Lowercase, e.g. "utf-8", "gb18030", "big5-hkscs", "utf-16le". Nil for an encoding
    /// without one.
    static func ianaName(of encoding: String.Encoding) -> String? {
        let encoding = CFStringConvertNSStringEncodingToEncoding(encoding.rawValue)
        guard encoding != kCFStringEncodingInvalidId else { return nil }
        return CFStringConvertEncodingToIANACharSetName(encoding) as String?
    }

    /// The encoding a stored name stands for; nil for a name Foundation does not know.
    static func encoding(ianaName name: String) -> String.Encoding? {
        let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard encoding != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
    }
}
