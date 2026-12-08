import CoreFoundation
import Foundation

/// The text encodings both importers name (TXT files, EPUB content documents and entry
/// names), the IANA charset names stored for them, and how GB18030 is told from Big5.
public enum TextEncodings {
    /// A superset of GB2312 and GBK, which real files labeled with either overflow.
    public static let gb18030 = encoding(.GB_18030_2000)
    /// Big5 as Taiwanese files use it.
    public static let big5 = encoding(.big5)
    /// Big5 with the HKSCS extensions: a superset of plain Big5 that also decodes the
    /// vendor-extension characters common in Taiwanese and Hong Kong files. It reads a few of
    /// plain Big5's punctuation marks as other characters, some followed by a private-use
    /// mark (the small-form commas, for one).
    public static let big5HKSCS = encoding(.big5_HKSCS_1999)

    /// The encoding a CoreFoundation constant stands for.
    public static func encoding(_ encoding: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
    }

    /// The lowercase IANA charset name, e.g. "utf-8", "gb18030", "big5-hkscs", "utf-16le";
    /// nil for an encoding without one.
    public static func ianaName(of encoding: String.Encoding) -> String? {
        let encoding = CFStringConvertNSStringEncodingToEncoding(encoding.rawValue)
        guard encoding != kCFStringEncodingInvalidId else { return nil }
        return CFStringConvertEncodingToIANACharSetName(encoding) as String?
    }

    /// The encoding an IANA charset name stands for; nil for a name Foundation does not know.
    public static func encoding(ianaName name: String) -> String.Encoding? {
        let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard encoding != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
    }

    /// Bytes of `detectChinese`'s sample, at most.
    static let sampleSize = 1 << 16

    /// GB18030 or Big5-HKSCS, as Foundation's detector tells them apart on a sample from the
    /// line that holds the first non-ASCII byte (from at most half a sample before that byte,
    /// so the sample always holds the bytes that decide); nil when it picks neither. Every
    /// Big5 byte pair is also a GB18030 one, so "the first encoding that decodes" cannot tell
    /// them apart: only the detector, which weighs what the characters are, can. `others` are
    /// suggested to the detector as well.
    public static func detectChinese(_ data: Data, suggesting others: [String.Encoding] = []) -> String.Encoding? {
        let sample = data.withUnsafeBytes { raw -> Data in
            // Start at the line holding the first non-ASCII byte (every byte before it is
            // ASCII, so the sample never begins inside a multi-byte character) and end on a
            // line break when the window holds one (0x0A is never a trail byte).
            let first = raw.firstIndex { $0 >= 0x80 } ?? 0
            var start = first
            while start > 0 && raw[start - 1] != 0x0A && first - start < sampleSize / 2 { start -= 1 }
            var end = min(start + sampleSize, raw.count)
            if end < raw.count {
                var cut = end
                while cut > start && raw[cut - 1] != 0x0A { cut -= 1 }
                if cut > start { end = cut }
            }
            return Data(raw[start..<end])
        }
        guard !sample.isEmpty else { return nil }
        let candidates = [gb18030, big5HKSCS] + others
        let detected = NSString.stringEncoding(
            for: sample,
            encodingOptions: [
                .suggestedEncodingsKey: candidates.map { NSNumber(value: $0.rawValue) },
                .useOnlySuggestedEncodingsKey: true,
                .allowLossyKey: true,
            ],
            convertedString: nil,
            usedLossyConversion: nil
        )
        return [gb18030, big5HKSCS].first { $0.rawValue == detected }
    }
}
