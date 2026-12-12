import Foundation

/// A CSS token, after CSS Syntax Module Level 3 §4, as much of it as the book's styles need.
/// Names keep their case; callers lowercase what CSS compares case-insensitively.
enum CSSToken: Sendable, Equatable {
    case ident(String)
    /// A name directly followed by "(": the function's arguments are the tokens up to the
    /// matching `.closeParen`.
    case function(String)
    case atKeyword(String)
    /// `#name`; `isIdentifier` when the name could be an id selector.
    case hash(String, isIdentifier: Bool)
    case string(String)
    case url(String)
    case badString
    case badURL
    case number(Double)
    case percentage(Double)
    /// A number with a unit, the unit lowercased.
    case dimension(Double, unit: String)
    case whitespace
    case colon, semicolon, comma
    case openSquare, closeSquare, openParen, closeParen, openCurly, closeCurly
    case delim(Unicode.Scalar)
    /// `<!--` and `-->`, which old style sheets wrap themselves in.
    case cdo, cdc

    var isWhitespace: Bool { self == .whitespace }
}

/// Splits style sheet text into tokens. Never fails: whatever the input, every step consumes
/// at least one character, so there are never more tokens than characters plus one.
struct CSSTokenizer {
    private let input: [Unicode.Scalar]
    private var position = 0

    /// Longest name, string or number kept whole; longer ones are cut (their tokens still end
    /// where the source's do). Real names are far shorter; the cap bounds what one token costs.
    static let maxTokenLength = 4096

    init(_ text: String) {
        // CSS Syntax §3.3: CR, CRLF and FF are newlines; NUL becomes U+FFFD.
        var scalars: [Unicode.Scalar] = []
        scalars.reserveCapacity(text.utf8.count)
        var previousWasCR = false
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\r":
                scalars.append("\n")
                previousWasCR = true
                continue
            case "\n" where previousWasCR:
                break
            case "\u{0C}":
                scalars.append("\n")
            case "\u{0}":
                scalars.append("\u{FFFD}")
            default:
                scalars.append(scalar)
            }
            previousWasCR = false
        }
        input = scalars
    }

    /// All tokens, comments dropped.
    static func tokenize(_ text: String) -> [CSSToken] {
        var tokenizer = CSSTokenizer(text)
        var tokens: [CSSToken] = []
        while let token = tokenizer.next() {
            tokens.append(token)
        }
        return tokens
    }

    // MARK: Reading

    private func peek(_ offset: Int = 0) -> Unicode.Scalar? {
        let index = position + offset
        return index < input.count ? input[index] : nil
    }

    private mutating func advance(_ count: Int = 1) {
        position = min(position + count, input.count)
    }

    private static func isDigit(_ scalar: Unicode.Scalar?) -> Bool {
        guard let scalar else { return false }
        return scalar.value >= 0x30 && scalar.value <= 0x39
    }

    private static func isHexDigit(_ scalar: Unicode.Scalar?) -> Bool {
        guard let value = scalar?.value else { return false }
        return (0x30...0x39).contains(value) || (0x41...0x46).contains(value) || (0x61...0x66).contains(value)
    }

    private static func isNameStart(_ scalar: Unicode.Scalar?) -> Bool {
        guard let value = scalar?.value else { return false }
        return (0x41...0x5A).contains(value) || (0x61...0x7A).contains(value) || value == 0x5F || value >= 0x80
    }

    private static func isName(_ scalar: Unicode.Scalar?) -> Bool {
        isNameStart(scalar) || isDigit(scalar) || scalar == "-"
    }

    private static func isWhitespace(_ scalar: Unicode.Scalar?) -> Bool {
        scalar == " " || scalar == "\t" || scalar == "\n"
    }

    /// §4.3.8: a backslash not followed by a newline.
    private func startsEscape(at offset: Int = 0) -> Bool {
        peek(offset) == "\\" && peek(offset + 1) != "\n"
    }

    /// §4.3.9.
    private func startsIdentifier(at offset: Int = 0) -> Bool {
        let first = peek(offset)
        if first == "-" {
            return Self.isNameStart(peek(offset + 1)) || peek(offset + 1) == "-" || startsEscape(at: offset + 1)
        }
        return Self.isNameStart(first) || startsEscape(at: offset)
    }

    /// §4.3.10.
    private func startsNumber(at offset: Int = 0) -> Bool {
        let first = peek(offset)
        if first == "+" || first == "-" {
            return Self.isDigit(peek(offset + 1)) || (peek(offset + 1) == "." && Self.isDigit(peek(offset + 2)))
        }
        if first == "." { return Self.isDigit(peek(offset + 1)) }
        return Self.isDigit(first)
    }

    // MARK: Tokens

    mutating func next() -> CSSToken? {
        // Comments are not tokens.
        while peek() == "/" && peek(1) == "*" {
            advance(2)
            while position < input.count, !(peek() == "*" && peek(1) == "/") { advance() }
            advance(2)
        }
        guard let scalar = peek() else { return nil }

        switch scalar {
        case " ", "\t", "\n":
            while Self.isWhitespace(peek()) { advance() }
            return .whitespace
        case "\"", "'":
            advance()
            return consumeString(until: scalar)
        case "#":
            if Self.isName(peek(1)) || startsEscape(at: 1) {
                let isIdentifier = startsIdentifier(at: 1)
                advance()
                return .hash(consumeName(), isIdentifier: isIdentifier)
            }
            advance()
            return .delim(scalar)
        case "(": advance(); return .openParen
        case ")": advance(); return .closeParen
        case "[": advance(); return .openSquare
        case "]": advance(); return .closeSquare
        case "{": advance(); return .openCurly
        case "}": advance(); return .closeCurly
        case ",": advance(); return .comma
        case ":": advance(); return .colon
        case ";": advance(); return .semicolon
        case "+", ".":
            if startsNumber() { return consumeNumeric() }
            advance()
            return .delim(scalar)
        case "-":
            if startsNumber() { return consumeNumeric() }
            if peek(1) == "-" && peek(2) == ">" {
                advance(3)
                return .cdc
            }
            if startsIdentifier() { return consumeIdentLike() }
            advance()
            return .delim(scalar)
        case "<":
            if peek(1) == "!" && peek(2) == "-" && peek(3) == "-" {
                advance(4)
                return .cdo
            }
            advance()
            return .delim(scalar)
        case "@":
            if startsIdentifier(at: 1) {
                advance()
                return .atKeyword(consumeName())
            }
            advance()
            return .delim(scalar)
        case "\\":
            if startsEscape() { return consumeIdentLike() }
            advance()
            return .delim(scalar)
        default:
            if Self.isDigit(scalar) { return consumeNumeric() }
            if Self.isNameStart(scalar) { return consumeIdentLike() }
            advance()
            return .delim(scalar)
        }
    }

    /// §4.3.5, after the opening quote.
    private mutating func consumeString(until ending: Unicode.Scalar) -> CSSToken {
        var value = String.UnicodeScalarView()
        var length = 0
        while let scalar = peek() {
            if scalar == ending {
                advance()
                return .string(String(value))
            }
            if scalar == "\n" {
                // Not consumed: the newline ends the bad string.
                return .badString
            }
            if scalar == "\\" {
                if peek(1) == nil {
                    advance()
                    continue
                }
                if peek(1) == "\n" {
                    advance(2)
                    continue
                }
                advance()
                let escaped = consumeEscape()
                if length < Self.maxTokenLength { value.append(escaped); length += 1 }
                continue
            }
            advance()
            if length < Self.maxTokenLength { value.append(scalar); length += 1 }
        }
        return .string(String(value))
    }

    /// §4.3.7, after the backslash.
    private mutating func consumeEscape() -> Unicode.Scalar {
        guard let first = peek() else { return "\u{FFFD}" }
        guard Self.isHexDigit(first) else {
            advance()
            return first
        }
        var value: UInt32 = 0
        var digits = 0
        while digits < 6, let scalar = peek(), Self.isHexDigit(scalar) {
            value = value * 16 + UInt32(Self.hexValue(scalar))
            digits += 1
            advance()
        }
        if Self.isWhitespace(peek()) { advance() }
        guard value != 0, let scalar = Unicode.Scalar(value) else { return "\u{FFFD}" }
        return scalar
    }

    private static func hexValue(_ scalar: Unicode.Scalar) -> Int {
        switch scalar.value {
        case 0x30...0x39: Int(scalar.value - 0x30)
        case 0x41...0x46: Int(scalar.value - 0x41 + 10)
        case 0x61...0x66: Int(scalar.value - 0x61 + 10)
        default: 0
        }
    }

    /// §4.3.12.
    private mutating func consumeName() -> String {
        var name = String.UnicodeScalarView()
        var length = 0
        while true {
            if Self.isName(peek()), let scalar = peek() {
                advance()
                if length < Self.maxTokenLength { name.append(scalar); length += 1 }
            } else if startsEscape() {
                advance()
                let escaped = consumeEscape()
                if length < Self.maxTokenLength { name.append(escaped); length += 1 }
            } else {
                return String(name)
            }
        }
    }

    /// §4.3.4.
    private mutating func consumeIdentLike() -> CSSToken {
        let name = consumeName()
        if name.lowercased() == "url", peek() == "(" {
            advance()
            while Self.isWhitespace(peek()), Self.isWhitespace(peek(1)) { advance() }
            if peek() == "\"" || peek() == "'" || (Self.isWhitespace(peek()) && (peek(1) == "\"" || peek(1) == "'")) {
                return .function(name)
            }
            return consumeURL()
        }
        if peek() == "(" {
            advance()
            return .function(name)
        }
        return .ident(name)
    }

    /// §4.3.6, after "url(".
    private mutating func consumeURL() -> CSSToken {
        var value = String.UnicodeScalarView()
        var length = 0
        while Self.isWhitespace(peek()) { advance() }
        while let scalar = peek() {
            switch scalar {
            case ")":
                advance()
                return .url(String(value))
            case " ", "\t", "\n":
                while Self.isWhitespace(peek()) { advance() }
                if peek() == ")" || peek() == nil {
                    advance()
                    return .url(String(value))
                }
                consumeBadURLRemnants()
                return .badURL
            case "\"", "'", "(":
                consumeBadURLRemnants()
                return .badURL
            case "\\":
                if startsEscape() {
                    advance()
                    let escaped = consumeEscape()
                    if length < Self.maxTokenLength { value.append(escaped); length += 1 }
                } else {
                    consumeBadURLRemnants()
                    return .badURL
                }
            default:
                advance()
                if length < Self.maxTokenLength { value.append(scalar); length += 1 }
            }
        }
        return .url(String(value))
    }

    /// §4.3.14.
    private mutating func consumeBadURLRemnants() {
        while let scalar = peek() {
            if scalar == ")" {
                advance()
                return
            }
            if startsEscape() {
                advance()
                _ = consumeEscape()
            } else {
                advance()
            }
        }
    }

    /// §4.3.3 and §4.3.13.
    private mutating func consumeNumeric() -> CSSToken {
        var text = ""
        var length = 0
        func take(_ scalar: Unicode.Scalar) {
            if length < 64 { text.unicodeScalars.append(scalar); length += 1 }
        }
        if let sign = peek(), sign == "+" || sign == "-" {
            take(sign)
            advance()
        }
        while Self.isDigit(peek()), let digit = peek() {
            take(digit)
            advance()
        }
        if peek() == ".", Self.isDigit(peek(1)) {
            take(".")
            advance()
            while Self.isDigit(peek()), let digit = peek() {
                take(digit)
                advance()
            }
        }
        if let e = peek(), e == "e" || e == "E" {
            let signed = peek(1) == "+" || peek(1) == "-"
            if Self.isDigit(peek(signed ? 2 : 1)) {
                take("e")
                advance()
                if signed, let sign = peek() {
                    take(sign)
                    advance()
                }
                while Self.isDigit(peek()), let digit = peek() {
                    take(digit)
                    advance()
                }
            }
        }
        // Over-long digit strings are cut, so the value may be off; such values are nonsense
        // anyway, and a non-finite one is refused where values are read.
        let value = Double(text) ?? 0
        if startsIdentifier() {
            return .dimension(value, unit: consumeName().lowercased())
        }
        if peek() == "%" {
            advance()
            return .percentage(value)
        }
        return .number(value)
    }
}
