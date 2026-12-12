import Foundation

/// A tiny HUFF/CDIC encoder for the tests, written from the same description as the
/// reader's decoder (see `HuffCDICDecoder`).
///
/// The dictionary holds every byte value as a stored phrase, a few common byte pairs and
/// triples of the training text, and one compressed phrase (the two phrases that most often
/// follow each other, itself written as codes), so a decoder must expand phrases
/// recursively. Code lengths
/// come from a Huffman tree over how often the text uses each phrase; codes are canonical,
/// numbered down from each length's highest, longer ones below shorter ones. With 256 byte
/// values among the phrases the longest code has at least 8 bits, so the zero bits that pad
/// a record's last byte never make a code.
struct HuffCDICEncoder {
    /// Phrases per CDIC record (2^bits): small, so a dictionary spans several records.
    static let bitsPerDictionary = 7

    private struct Phrase {
        var expansion: [UInt8]
        /// Nil for a stored phrase; the phrases a compressed one is written as.
        var parts: [Int]?
    }

    /// In dictionary order (by code length, then symbol order).
    private var phrases: [Phrase] = []
    /// Per phrase: the code and its length.
    private var codes: [(code: UInt32, length: Int)] = []
    private var cacheTable: [UInt32] = []
    private var baseTable: [UInt32] = []
    /// Multi-byte phrases by their expansion, for tokenizing.
    private var lookup: [[UInt8]: Int] = [:]
    /// The phrase of each byte value.
    private var bytePhrases: [Int] = Array(0...255)
    /// How often the training text uses the compressed phrase.
    private(set) var compressedPhraseUses = 0
    private var longest = 1

    init(training text: [UInt8]) {
        // Candidate phrases: all bytes, then the most frequent pairs and triples.
        var symbols: [Phrase] = (0...255).map { Phrase(expansion: [UInt8($0)], parts: nil) }
        var counts: [[UInt8]: Int] = [:]
        for length in 2...3 where text.count >= length {
            for start in 0...(text.count - length) {
                counts[Array(text[start..<(start + length)]), default: 0] += 1
            }
        }
        let common = counts.filter { $0.value >= 3 }.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.lexicographicallyPrecedes($1.key) }
        for (expansion, _) in common.prefix(120) {
            symbols.append(Phrase(expansion: expansion, parts: nil))
        }
        func tokenizer() -> [[UInt8]: Int] {
            var lookup: [[UInt8]: Int] = [:]
            for (index, symbol) in symbols.enumerated() where symbol.expansion.count > 1 {
                lookup[symbol.expansion] = index
            }
            return lookup
        }
        // One compressed phrase: the two tokens that most often follow each other, written
        // as their codes.
        var tokens = Self.tokenize(text, lookup: tokenizer(), longest: 3, bytes: bytePhrases)
        var bigrams: [[Int]: Int] = [:]
        for (a, b) in zip(tokens, tokens.dropFirst()) { bigrams[[a, b], default: 0] += 1 }
        if let (parts, _) = bigrams.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key.lexicographicallyPrecedes($1.key) }) {
            symbols.append(Phrase(expansion: symbols[parts[0]].expansion + symbols[parts[1]].expansion, parts: parts))
        }
        let maxLength = symbols.map(\.expansion.count).max() ?? 1
        tokens = Self.tokenize(text, lookup: tokenizer(), longest: maxLength, bytes: bytePhrases)
        var frequencies = [Int](repeating: 1, count: symbols.count)
        for token in tokens {
            frequencies[token] += 1
            if symbols[token].parts != nil { compressedPhraseUses += 1 }
        }

        // Huffman code lengths.
        let lengths = Self.codeLengths(frequencies)
        precondition(lengths.allSatisfy { $0 <= 32 }, "fixture text too skewed for 32-bit codes")
        let order = symbols.indices.sorted { lengths[$0] != lengths[$1] ? lengths[$0] < lengths[$1] : $0 < $1 }
        var newIndex = [Int](repeating: 0, count: symbols.count)
        for (position, old) in order.enumerated() { newIndex[old] = position }
        phrases = order.map { old in
            var phrase = symbols[old]
            phrase.parts = phrase.parts?.map { newIndex[$0] }
            return phrase
        }
        let sortedLengths = order.map { lengths[$0] }

        // Canonical codes counted up (shorter first), then complemented, so that within a
        // length they count down and longer codes sort below shorter ones.
        var countOfLength = [Int](repeating: 0, count: 34)
        for length in sortedLengths { countOfLength[length] += 1 }
        var firstCode = [Int](repeating: 0, count: 34)
        var code = 0
        for length in 1...32 {
            code = (code + countOfLength[length - 1]) << 1
            firstCode[length] = code
        }
        var next = firstCode
        var firstIndex = [Int](repeating: -1, count: 34)
        for (index, length) in sortedLengths.enumerated() {
            let canonical = next[length]
            next[length] += 1
            let complemented = (1 << length) - 1 - canonical
            codes.append((UInt32(complemented), length))
            if firstIndex[length] < 0 { firstIndex[length] = index }
        }
        // The phrase index is (highest code of the length + index of its first phrase)
        // minus the code: the "maximum" each table stores.
        var maxStored = [Int](repeating: 0, count: 34)
        var minCode = [Int](repeating: 0, count: 34)
        for length in 1...32 {
            minCode[length] = (1 << length) - firstCode[length] - countOfLength[length]
            if countOfLength[length] > 0 {
                maxStored[length] = ((1 << length) - 1 - firstCode[length]) + firstIndex[length]
            }
        }
        for length in 1...32 {
            baseTable.append(UInt32(minCode[length]))
            baseTable.append(UInt32(truncatingIfNeeded: maxStored[length]))
        }
        for prefix in 0..<256 {
            if let length = (1...8).first(where: { length in
                countOfLength[length] > 0 && codes.contains { $0.length == length && Int($0.code) == prefix >> (8 - length) }
            }) {
                cacheTable.append(UInt32(length) | 0x80 | UInt32(maxStored[length]) << 8)
            } else {
                let longer = codes.filter { $0.length > 8 && Int($0.code >> UInt32($0.length - 8)) == prefix }.map(\.length)
                cacheTable.append(UInt32(longer.min() ?? 9))
            }
        }
        for (index, phrase) in phrases.enumerated() {
            if phrase.expansion.count > 1 {
                lookup[phrase.expansion] = index
            } else if phrase.parts == nil, let byte = phrase.expansion.first {
                bytePhrases[Int(byte)] = index
            }
        }
        longest = phrases.map(\.expansion.count).max() ?? 1
    }

    /// The HUFF record and the CDIC records.
    func records() -> [[UInt8]] {
        var huff: [UInt8] = Array("HUFF".utf8)
        huff.appendUInt32(24)
        huff.appendUInt32(24)
        huff.appendUInt32(24 + 1024)
        huff.appendUInt32(24 + 1024 + 256)
        huff.appendUInt32(24 + 2 * 1024 + 256)
        for value in cacheTable { huff.appendUInt32(Int(value)) }
        for value in baseTable { huff.appendUInt32(Int(value)) }
        // The little-endian copies, which readers of the big-endian tables skip.
        huff += [UInt8](repeating: 0, count: 1024 + 256)

        var records = [huff]
        let perRecord = 1 << Self.bitsPerDictionary
        var start = 0
        while start < phrases.count {
            let slice = phrases[start..<min(start + perRecord, phrases.count)]
            var record: [UInt8] = Array("CDIC".utf8)
            record.appendUInt32(16)
            record.appendUInt32(phrases.count)
            record.appendUInt32(Self.bitsPerDictionary)
            var table: [UInt8] = []
            var body: [UInt8] = []
            let tableSize = 2 * slice.count
            for phrase in slice {
                table.appendUInt16(tableSize + body.count)
                if let parts = phrase.parts {
                    let bytes = encode(tokens: parts)
                    body.appendUInt16(bytes.count)
                    body += bytes
                } else {
                    body.appendUInt16(phrase.expansion.count | 0x8000)
                    body += phrase.expansion
                }
            }
            records.append(record + table + body)
            start += perRecord
        }
        return records
    }

    /// One text record's codes.
    func encode(_ text: [UInt8]) -> [UInt8] {
        encode(tokens: Self.tokenize(text, lookup: lookup, longest: longest, bytes: bytePhrases))
    }

    private func encode(tokens: [Int]) -> [UInt8] {
        var output: [UInt8] = []
        var accumulator: UInt64 = 0
        var bits = 0
        for token in tokens {
            let (code, length) = codes[token]
            accumulator = accumulator << UInt64(length) | UInt64(code)
            bits += length
            while bits >= 8 {
                output.append(UInt8((accumulator >> UInt64(bits - 8)) & 0xFF))
                bits -= 8
            }
        }
        if bits > 0 { output.append(UInt8((accumulator << UInt64(8 - bits)) & 0xFF)) }
        return output
    }

    /// Greedy longest match against the multi-byte phrases, else the byte itself.
    private static func tokenize(_ text: [UInt8], lookup: [[UInt8]: Int], longest: Int, bytes: [Int]) -> [Int] {
        var tokens: [Int] = []
        var position = 0
        while position < text.count {
            var matched = false
            var length = min(longest, text.count - position)
            while length > 1 {
                if let index = lookup[Array(text[position..<(position + length)])] {
                    tokens.append(index)
                    position += length
                    matched = true
                    break
                }
                length -= 1
            }
            if !matched {
                tokens.append(bytes[Int(text[position])])
                position += 1
            }
        }
        return tokens
    }

    /// Code lengths of a Huffman tree over the frequencies.
    private static func codeLengths(_ frequencies: [Int]) -> [Int] {
        var nodes: [(weight: Int, leaves: [Int])] = frequencies.enumerated().map { ($0.element, [$0.offset]) }
        var lengths = [Int](repeating: 0, count: frequencies.count)
        while nodes.count > 1 {
            nodes.sort { $0.weight != $1.weight ? $0.weight > $1.weight : $0.leaves[0] > $1.leaves[0] }
            let a = nodes.removeLast()
            let b = nodes.removeLast()
            for leaf in a.leaves + b.leaves { lengths[leaf] += 1 }
            nodes.append((a.weight + b.weight, a.leaves + b.leaves))
        }
        return lengths
    }
}
