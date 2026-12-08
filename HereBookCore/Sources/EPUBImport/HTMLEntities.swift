import Foundation

/// The named character entities of HTML 4 / XHTML 1 (everything except the five XML ones).
/// Content documents use them freely, but they are only declared in the XHTML DTD, which is never loaded.
public enum HTMLEntities {
    /// Makes character references safe for an XML parser that has no DTD: `&name;` becomes `&#N;`
    /// for every known HTML entity, and an ampersand that starts no reference at all becomes `&amp;`.
    /// CDATA sections and all other bytes are left alone. Works on any ASCII-compatible encoding;
    /// UTF-16/32 input is returned unchanged.
    static func sanitizingReferences(in data: Data) -> Data {
        guard data.count >= 2, data.contains(0x26) else { return data }
        let head = data.prefix(2)
        if head.elementsEqual([0xFF, 0xFE]) || head.elementsEqual([0xFE, 0xFF]) || head.contains(0) {
            return data
        }
        let cdata = cdataRanges(in: data)

        var output = Data()
        var changed = false
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            let count = bytes.count
            var copied = 0
            var index = 0
            var cdataIndex = 0
            func replace(_ range: Range<Int>, with replacement: String) {
                if !changed { output.reserveCapacity(count + 64) }
                changed = true
                output.append(contentsOf: bytes[copied..<range.lowerBound])
                output.append(contentsOf: replacement.utf8)
                copied = range.upperBound
            }
            while index < count, let found = memchr(bytes.baseAddress! + index, 0x26, count - index) {
                let ampersand = bytes.baseAddress!.distance(to: found)
                index = ampersand + 1
                while cdataIndex < cdata.count, cdata[cdataIndex].upperBound <= ampersand { cdataIndex += 1 }
                if cdataIndex < cdata.count, cdata[cdataIndex].contains(ampersand) { continue }

                var end = index
                if end < count, bytes[end] == 0x23 {
                    // &#123; or &#x1F;
                    end += 1
                    let isHex = end < count && (bytes[end] == 0x78 || bytes[end] == 0x58)
                    if isHex { end += 1 }
                    let digits = end
                    while end < count, end - digits < 8, isHex ? isHexDigit(bytes[end]) : isDigit(bytes[end]) { end += 1 }
                    if end == digits || end >= count || bytes[end] != 0x3B {
                        replace(ampersand..<index, with: "&amp;")
                    }
                    continue
                }
                while end < count, end - index < maxNameLength, isNameByte(bytes[end]) { end += 1 }
                guard end > index, end < count, bytes[end] == 0x3B, !isDigit(bytes[index]) else {
                    replace(ampersand..<index, with: "&amp;")
                    continue
                }
                if let codePoint = codePoints[String(decoding: bytes[index..<end], as: UTF8.self)] {
                    replace(ampersand..<(end + 1), with: "&#\(codePoint);")
                    index = end + 1
                }
            }
            if changed {
                output.append(contentsOf: bytes[copied..<count])
            }
        }
        return changed ? output : data
    }

    private static func cdataRanges(in data: Data) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var search = data.startIndex..<data.endIndex
        while let open = data.range(of: Data("<![CDATA[".utf8), in: search) {
            let close = data.range(of: Data("]]>".utf8), in: open.upperBound..<data.endIndex)
            let end = close?.upperBound ?? data.endIndex
            ranges.append((open.lowerBound - data.startIndex)..<(end - data.startIndex))
            search = end..<data.endIndex
        }
        return ranges
    }

    /// Longest name a reference may have before it is taken for a stray ampersand.
    private static let maxNameLength = 32

    /// `text` with its character references read, as a browser shows them: `&#N;`, `&#xN;`,
    /// the HTML named ones and the five XML ones, in one pass (`&amp;lt;` is `&lt;`). An
    /// ampersand that starts no known reference stays as it is.
    public static func decodingReferences(in text: String) -> String {
        guard text.contains("&") else { return text }
        let scalars = Array(text.unicodeScalars)
        var result = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            if scalars[index] == "&", let (scalar, end) = reference(in: scalars, at: index) {
                result.append(scalar)
                index = end
            } else {
                result.append(scalars[index])
                index += 1
            }
        }
        return String(result)
    }

    /// The character the reference at `start` (an ampersand) stands for, and where it ends.
    private static func reference(in scalars: [Unicode.Scalar], at start: Int) -> (Unicode.Scalar, Int)? {
        var index = start + 1
        var name = ""
        while index < scalars.count, scalars[index] != ";", index - start <= maxNameLength {
            name.unicodeScalars.append(scalars[index])
            index += 1
        }
        guard index < scalars.count, scalars[index] == ";", !name.isEmpty else { return nil }
        let value: UInt32?
        if name.hasPrefix("#x") || name.hasPrefix("#X") {
            value = name.dropFirst(2).allSatisfy(\.isHexDigit) ? UInt32(name.dropFirst(2), radix: 16) : nil
        } else if name.hasPrefix("#") {
            value = name.dropFirst().allSatisfy({ $0.isASCII && $0.isWholeNumber }) ? UInt32(name.dropFirst(), radix: 10) : nil
        } else {
            value = xmlNames[name] ?? codePoints[name]
        }
        guard let value, value != 0, let scalar = Unicode.Scalar(value) else { return nil }
        return (scalar, index + 1)
    }

    private static let xmlNames: [String: UInt32] = ["amp": 0x26, "lt": 0x3C, "gt": 0x3E, "quot": 0x22, "apos": 0x27]

    private static func isDigit(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte)
    }

    private static func isHexDigit(_ byte: UInt8) -> Bool {
        isDigit(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
    }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        isDigit(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
            || byte == 0x2E || byte == 0x2D || byte == 0x5F || byte == 0x3A
    }

    static let codePoints: [String: UInt32] = {
        var table: [String: UInt32] = [:]
        // U+00A0 ... U+00FF, in code point order.
        for (offset, name) in latin1.split(separator: " ").enumerated() {
            table[String(name)] = 0xA0 + UInt32(offset)
        }
        for pair in symbolsAndSpecial.split(whereSeparator: \.isWhitespace) {
            let parts = pair.split(separator: ":")
            table[String(parts[0])] = UInt32(parts[1])!
        }
        return table
    }()

    private static let latin1 = """
        nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr \
        deg plusmn sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest \
        Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml \
        ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig \
        agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml \
        eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml
        """

    private static let symbolsAndSpecial = """
        OElig:338 oelig:339 Scaron:352 scaron:353 Yuml:376 fnof:402 circ:710 tilde:732
        Alpha:913 Beta:914 Gamma:915 Delta:916 Epsilon:917 Zeta:918 Eta:919 Theta:920 Iota:921 Kappa:922
        Lambda:923 Mu:924 Nu:925 Xi:926 Omicron:927 Pi:928 Rho:929 Sigma:931 Tau:932 Upsilon:933 Phi:934
        Chi:935 Psi:936 Omega:937
        alpha:945 beta:946 gamma:947 delta:948 epsilon:949 zeta:950 eta:951 theta:952 iota:953 kappa:954
        lambda:955 mu:956 nu:957 xi:958 omicron:959 pi:960 rho:961 sigmaf:962 sigma:963 tau:964 upsilon:965
        phi:966 chi:967 psi:968 omega:969 thetasym:977 upsih:978 piv:982
        ensp:8194 emsp:8195 thinsp:8201 zwnj:8204 zwj:8205 lrm:8206 rlm:8207 ndash:8211 mdash:8212
        lsquo:8216 rsquo:8217 sbquo:8218 ldquo:8220 rdquo:8221 bdquo:8222 dagger:8224 Dagger:8225
        bull:8226 hellip:8230 permil:8240 prime:8242 Prime:8243 lsaquo:8249 rsaquo:8250 oline:8254
        frasl:8260 euro:8364 image:8465 weierp:8472 real:8476 trade:8482 alefsym:8501
        larr:8592 uarr:8593 rarr:8594 darr:8595 harr:8596 crarr:8629
        lArr:8656 uArr:8657 rArr:8658 dArr:8659 hArr:8660
        forall:8704 part:8706 exist:8707 empty:8709 nabla:8711 isin:8712 notin:8713 ni:8715 prod:8719
        sum:8721 minus:8722 lowast:8727 radic:8730 prop:8733 infin:8734 ang:8736 and:8743 or:8744
        cap:8745 cup:8746 int:8747 there4:8756 sim:8764 cong:8773 asymp:8776 ne:8800 equiv:8801
        le:8804 ge:8805 sub:8834 sup:8835 nsub:8836 sube:8838 supe:8839 oplus:8853 otimes:8855
        perp:8869 sdot:8901 lceil:8968 rceil:8969 lfloor:8970 rfloor:8971 lang:9001 rang:9002
        loz:9674 spades:9824 clubs:9827 hearts:9829 diams:9830
        """
}
