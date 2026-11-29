import Foundation

/// How the text encoding of a TXT file was decided.
public struct TXTEncodingDetection: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        /// Chosen by the caller (`TXTBook.Options.encoding`).
        case manual
        case byteOrderMark
        /// The whole file is well-formed UTF-8.
        case validUTF8
        /// Statistical guess (UTF-16 without BOM, nearly valid UTF-8, GB18030 vs Big5).
        case heuristic
        /// Nothing matched; GB18030 was assumed.
        case fallback
    }

    public var encoding: String.Encoding
    public var source: Source

    /// True when the encoding was inferred from the bytes rather than declared or proven.
    public var isGuess: Bool { source == .heuristic || source == .fallback }

    public init(encoding: String.Encoding, source: Source) {
        self.encoding = encoding
        self.source = source
    }
}

/// Encoding detection and decoding for plain-text books.
public enum TXTEncoding {
    public static let gb18030 = encoding(.GB_18030_2000)
    /// Big5 with the HKSCS extensions: a superset of plain Big5 that also decodes the
    /// vendor-extension characters common in Taiwanese and Hong Kong files.
    public static let big5 = encoding(.big5_HKSCS_1999)

    /// Encodings worth offering in a manual-override picker.
    public static let manualChoices: [String.Encoding] = [
        .utf8, gb18030, big5, .utf16LittleEndian, .utf16BigEndian,
    ]

    private static func encoding(_ cf: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cf.rawValue)))
    }

    // MARK: Detection

    /// Order: BOM -> strict UTF-8 -> UTF-16 without BOM -> nearly valid UTF-8 ->
    /// Foundation's detector between GB18030 and Big5 -> GB18030.
    public static func detect(_ data: Data) -> TXTEncodingDetection {
        if let bom = byteOrderMark(in: data) {
            return TXTEncodingDetection(encoding: bom.encoding, source: .byteOrderMark)
        }
        let scan = data.withUnsafeBytes { scanUTF8($0) }
        if scan.invalid == 0 && scan.nulls == 0 {
            return TXTEncodingDetection(encoding: .utf8, source: .validUTF8)
        }
        // Foundation's detector never answers UTF-16 for BOM-less data (it reads the NUL
        // bytes as characters of a legacy encoding), so UTF-16 is scored here instead.
        if let utf16 = detectUTF16WithoutBOM(data) {
            return TXTEncodingDetection(encoding: utf16, source: .heuristic)
        }
        // A UTF-8 book with a few damaged bytes must not be reinterpreted as GB18030, and
        // neither must a short file that was cut inside its last character.
        let cutAtTheEnd = scan.multibyte >= 2 && data.withUnsafeBytes { endsInsideACharacter($0, invalidBytes: scan.invalid) }
        if scan.invalid == 0 || (scan.multibyte > 0 && scan.multibyte >= 20 * scan.invalid) || cutAtTheEnd {
            return TXTEncodingDetection(encoding: .utf8, source: .heuristic)
        }
        if let legacy = detectLegacy(data, firstNonASCII: scan.firstNonASCII ?? 0) {
            return TXTEncodingDetection(encoding: legacy, source: .heuristic)
        }
        return TXTEncodingDetection(encoding: gb18030, source: .fallback)
    }

    static func byteOrderMark(in data: Data) -> (encoding: String.Encoding, length: Int)? {
        let head = [UInt8](data.prefix(4))
        if head.starts(with: [0xEF, 0xBB, 0xBF]) { return (.utf8, 3) }
        // FF FE 00 00 is UTF-32 LE, unless the length says it is UTF-16 LE starting with U+0000.
        if head == [0xFF, 0xFE, 0x00, 0x00] && data.count % 4 == 0 { return (.utf32LittleEndian, 4) }
        if head == [0x00, 0x00, 0xFE, 0xFF] { return (.utf32BigEndian, 4) }
        if head.starts(with: [0xFF, 0xFE]) { return (.utf16LittleEndian, 2) }
        if head.starts(with: [0xFE, 0xFF]) { return (.utf16BigEndian, 2) }
        return nil
    }

    struct UTF8Scan: Equatable {
        var invalid = 0
        var multibyte = 0
        var nulls = 0
        var firstNonASCII: Int?
    }

    /// Strict UTF-8 validation (no overlongs, no surrogates, max U+10FFFF) that keeps counting
    /// after an error, so "a few bad bytes" can be told from "not UTF-8 at all".
    static func scanUTF8(_ bytes: UnsafeRawBufferPointer) -> UTF8Scan {
        var scan = UTF8Scan()
        let count = bytes.count
        var index = 0
        while index < count {
            let lead = bytes[index]
            if lead < 0x80 {
                if lead == 0 { scan.nulls += 1 }
                index += 1
                continue
            }
            if scan.firstNonASCII == nil { scan.firstNonASCII = index }
            let length: Int
            var secondRange: ClosedRange<UInt8> = 0x80...0xBF
            switch lead {
            case 0xC2...0xDF: length = 2
            case 0xE0: length = 3; secondRange = 0xA0...0xBF
            case 0xED: length = 3; secondRange = 0x80...0x9F
            case 0xE1...0xEF: length = 3
            case 0xF0: length = 4; secondRange = 0x90...0xBF
            case 0xF4: length = 4; secondRange = 0x80...0x8F
            case 0xF1...0xF3: length = 4
            default: length = 0
            }
            var valid = length > 0 && index + length <= count && secondRange.contains(bytes[index + 1])
            if valid && length > 2 {
                for offset in 2..<length where bytes[index + offset] & 0xC0 != 0x80 { valid = false }
            }
            if valid {
                scan.multibyte += 1
                index += length
            } else {
                scan.invalid += 1
                index += 1
            }
        }
        return scan
    }

    /// True when the `invalidBytes` invalid bytes of a scan are exactly an incomplete UTF-8
    /// sequence at the very end: a lead byte and fewer continuation bytes than it calls for.
    static func endsInsideACharacter(_ bytes: UnsafeRawBufferPointer, invalidBytes: Int) -> Bool {
        guard (1...3).contains(invalidBytes), bytes.count > invalidBytes else { return false }
        let tail = bytes[(bytes.count - invalidBytes)...]
        let expected: Int
        switch tail[tail.startIndex] {
        case 0xC2...0xDF: expected = 2
        case 0xE0...0xEF: expected = 3
        case 0xF0...0xF4: expected = 4
        default: return false
        }
        return expected > invalidBytes && tail.dropFirst().allSatisfy { $0 & 0xC0 == 0x80 }
    }

    private static let sampleSize = 1 << 16

    /// Scores both byte orders on a prefix; nil unless one clearly reads as text.
    static func detectUTF16WithoutBOM(_ data: Data) -> String.Encoding? {
        guard data.count >= 2, data.count % 2 == 0 else { return nil }
        let (little, big) = data.withUnsafeBytes { raw -> (Double, Double) in
            let sample = UnsafeRawBufferPointer(rebasing: raw.prefix(sampleSize))
            return (utf16Plausibility(sample, littleEndian: true), utf16Plausibility(sample, littleEndian: false))
        }
        // The decision rests on the gap: the wrong byte order of real text scores about 0.3.
        let best = max(little, big)
        guard best >= 0.75, abs(little - big) >= 0.3 else { return nil }
        return little > big ? .utf16LittleEndian : .utf16BigEndian
    }

    /// Fraction of the telling code units that are ordinary text characters when read in this
    /// byte order.
    private static func utf16Plausibility(_ bytes: UnsafeRawBufferPointer, littleEndian: Bool) -> Double {
        let unitCount = bytes.count / 2
        var plausible = 0
        var counted = 0
        for unit in 0..<unitCount {
            let first = UInt16(bytes[unit * 2]), second = UInt16(bytes[unit * 2 + 1])
            let value = littleEndian ? (second << 8 | first) : (first << 8 | second)
            switch value {
            case 0x30, 0x4E...0x9F:
                // "0" and "N"..."~" are U+3000 and U+4E00...U+9F00 in the other byte order,
                // and those are real characters too (the full-width space that indents nearly
                // every paragraph, 一). Such a unit says nothing either way: not scored.
                continue
            case 0x09, 0x0A, 0x0D, 0x20...0x7E, 0xA1...0xFF, 0x2010...0x205E:
                plausible += 1
            case 0x3000...0x30FF, 0x4E00...0x9FFF, 0xFF01...0xFFEF:
                if value & 0xFF == 0 { continue }
                plausible += 1
            default:
                break
            }
            counted += 1
        }
        // Too little evidence is no evidence.
        guard counted >= 8, counted * 20 >= unitCount else { return 0 }
        return Double(plausible) / Double(counted)
    }

    /// GB18030 or Big5, by Foundation's detector on a sample around the first non-ASCII byte.
    static func detectLegacy(_ data: Data, firstNonASCII: Int) -> String.Encoding? {
        let sample = data.withUnsafeBytes { raw -> Data in
            // Start at the line holding the first non-ASCII byte and end on a line break, so the
            // sample never begins or ends inside a multi-byte character (0x0A is never a trail byte).
            var start = min(firstNonASCII, raw.count)
            while start > 0 && raw[start - 1] != 0x0A { start -= 1 }
            var end = min(start + sampleSize, raw.count)
            if end < raw.count {
                var cut = end
                while cut > start && raw[cut - 1] != 0x0A { cut -= 1 }
                if cut > start { end = cut }
            }
            return Data(raw[start..<end])
        }
        guard !sample.isEmpty else { return nil }
        // UTF-16 is passed as the plan asks, although the detector does not pick it without a BOM.
        let candidates = [gb18030, big5, String.Encoding.utf16LittleEndian, .utf16BigEndian]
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
        return [gb18030, big5].first { $0.rawValue == detected }
    }

    // MARK: Decoding

    struct Decoded {
        var text: String
        /// Some bytes were not valid in the encoding and became U+FFFD.
        var hadInvalidBytes: Bool
    }

    /// Decodes the whole file, replacing invalid bytes with U+FFFD. A leading BOM that matches
    /// the encoding is dropped. Nil if the encoding is not supported by the system.
    static func decode(_ data: Data, as encoding: String.Encoding) -> Decoded? {
        var encoding = encoding
        var body = data
        if let bom = byteOrderMark(in: data) {
            let isGeneric = (encoding == .utf16 && bom.length == 2) || (encoding == .utf32 && bom.length == 4)
            if isGeneric { encoding = bom.encoding }
            if bom.encoding == encoding { body = data.dropFirst(bom.length) }
        }
        switch encoding {
        case .utf8, .ascii:
            if let text = String(data: body, encoding: .utf8) { return Decoded(text: text, hadInvalidBytes: false) }
            return Decoded(text: String(decoding: body, as: UTF8.self), hadInvalidBytes: true)
        case .utf16LittleEndian, .utf16, .utf16BigEndian:
            return decodeUnits(body, as: UTF16.self, littleEndian: encoding != .utf16BigEndian)
        case .utf32LittleEndian, .utf32, .utf32BigEndian:
            return decodeUnits(body, as: UTF32.self, littleEndian: encoding != .utf32BigEndian)
        default:
            return decodeMultiByte(body, as: encoding)
        }
    }

    private static func decodeUnits<Codec: UnicodeCodec>(
        _ data: Data, as codec: Codec.Type, littleEndian: Bool
    ) -> Decoded where Codec.CodeUnit: FixedWidthInteger {
        let width = MemoryLayout<Codec.CodeUnit>.size
        let count = data.count / width
        var units = [Codec.CodeUnit](repeating: 0, count: count)
        units.withUnsafeMutableBytes { destination in
            _ = data.copyBytes(to: destination, count: count * width)
        }
        if littleEndian != (1.littleEndian == 1) {
            for index in units.indices { units[index] = units[index].byteSwapped }
        }
        if data.count % width == 0, let text = String(validating: units, as: codec) {
            return Decoded(text: text, hadInvalidBytes: false)
        }
        return Decoded(text: String(decoding: units, as: codec), hadInvalidBytes: true)
    }

    /// GB18030 / Big5 and other ASCII-compatible encodings. Foundation only decodes strictly, so
    /// on failure the file is retried in blocks, then lines, and only damaged lines go byte by byte.
    private static func decodeMultiByte(_ data: Data, as encoding: String.Encoding) -> Decoded? {
        if let text = String(data: data, encoding: encoding) { return Decoded(text: text, hadInvalidBytes: false) }
        guard String(data: Data([0x41]), encoding: encoding) == "A" else { return nil }

        var text = ""
        text.reserveCapacity(data.count)
        forEachPiece(of: data, minimumSize: sampleSize) { block in
            if let decoded = String(data: block, encoding: encoding) {
                text += decoded
                return
            }
            forEachPiece(of: block, minimumSize: 1) { line in
                if let decoded = String(data: line, encoding: encoding) {
                    text += decoded
                } else {
                    decodeDamagedLine(line, as: encoding, into: &text)
                }
            }
        }
        return Decoded(text: text, hadInvalidBytes: true)
    }

    /// Calls `body` with consecutive slices that end just after a 0x0A and hold at least `minimumSize` bytes.
    private static func forEachPiece(of data: Data, minimumSize: Int, _ body: (Data) -> Void) {
        var start = data.startIndex
        while start < data.endIndex {
            var end = min(start + minimumSize, data.endIndex)
            if end < data.endIndex && data[end - 1] != 0x0A {
                end = data[end...].firstIndex(of: 0x0A).map { $0 + 1 } ?? data.endIndex
            }
            body(data[start..<end])
            start = end
        }
    }

    private static func decodeDamagedLine(_ line: Data, as encoding: String.Encoding, into text: inout String) {
        let bytes = [UInt8](line)
        var index = 0
        var lastWasReplacement = false
        while index < bytes.count {
            let lead = bytes[index]
            if lead < 0x80 {
                text.unicodeScalars.append(Unicode.Scalar(lead))
                lastWasReplacement = false
                index += 1
                continue
            }
            let next = index + 1 < bytes.count ? bytes[index + 1] : 0
            // GB18030 four-byte forms have a digit as second byte; everything else is two bytes.
            let length = encoding == gb18030 && (0x30...0x39).contains(next) ? 4 : 2
            if index + length <= bytes.count,
               let character = String(data: Data(bytes[index..<index + length]), encoding: encoding),
               !character.isEmpty {
                text += character
                lastWasReplacement = false
                index += length
            } else {
                // One U+FFFD per damaged run.
                if !lastWasReplacement { text.unicodeScalars.append("\u{FFFD}") }
                lastWasReplacement = true
                // A possible lead byte takes its non-ASCII partner with it; a byte that can
                // never be a lead (0x80, 0xFF) is a stray, and the character after it is intact.
                index += (0x81...0xFE).contains(lead) && next >= 0x80 ? 2 : 1
            }
        }
    }

    /// False for decoded binary data: too many control or replacement characters in the prefix.
    static func looksLikeText(_ text: String) -> Bool {
        var total = 0, bad = 0
        for scalar in text.unicodeScalars.prefix(200_000) {
            total += 1
            switch scalar.value {
            case 0x09...0x0D: break
            case 0x00...0x1F, 0x7F...0x9F, 0xFFFD, 0xFFFE, 0xFFFF: bad += 1
            default: break
            }
        }
        return bad * 50 <= total
    }
}
