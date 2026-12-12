import Foundation
import Synchronization

/// One parsed style sheet: its style rules, one per selector, in source order, indexed by
/// the rightmost compound's id, first class or type so an element is only tested against
/// rules that can match it. Immutable, so one parse serves every document of a book.
final class CSSStyleSheet: Sendable {
    struct Rule: Sendable {
        let selector: CSSSelector
        /// Index into `declarationBlocks`.
        let block: Int
    }

    let rules: [Rule]
    let declarationBlocks: [[CSSDeclaration]]
    /// The hrefs of `@import` rules whose media apply, in order. Their rules come before this
    /// sheet's own.
    let imports: [String]
    /// UTF-8 bytes parsed, not counting the insides of comments, strings and `url()`.
    let size: Int
    /// About the memory the parsed sheet holds, in bytes: what a cache of sheets counts. A
    /// sheet's rules take far more than their text (measured: 140 to 200 bytes per compound
    /// selector, 30 to 40 per declaration, besides the names).
    let cost: Int

    private let byID: [String: [Int]]
    private let byClass: [Substring: [Int]]
    private let byTag: [String: [Int]]
    private let universal: [Int]
    /// Some rule tests attributes: elements must gather theirs.
    let usesAttributes: Bool
    /// The ids rules name: only these decide an element's style.
    let referencedIDs: Set<String>
    /// Some rule asks for `:first-child` and the like: elements must know their place.
    let usesChildPositions: Bool

    /// Largest sheet parsed (`size`); the rest of a longer one is left out, from the end of the
    /// last rule that fits.
    static let maxSize = 1024 * 1024
    /// Most text looked at, the insides of comments, strings and `url()` included: a sheet
    /// can carry its fonts as data URLs ahead of its rules.
    static let maxTextSize = 8 * 1024 * 1024
    /// Most rules (one per selector) one sheet keeps.
    static let maxRules = 20_000
    /// Deepest `@media` nesting followed.
    static let maxNesting = 8

    convenience init(data: Data) {
        self.init(text: Self.decode(data))
    }

    init(text: String) {
        let (text, size) = Self.truncated(text)
        var parser = Parser(tokens: CSSTokenizer.tokenize(String(text)))
        parser.parseTopLevel()
        rules = parser.rules
        declarationBlocks = parser.blocks
        imports = parser.imports
        self.size = size

        var byID: [String: [Int]] = [:], byClass: [Substring: [Int]] = [:], byTag: [String: [Int]] = [:]
        var universal: [Int] = []
        var usesAttributes = false, usesChildPositions = false
        var referencedIDs: Set<String> = []
        var compoundCount = 0
        for (index, rule) in rules.enumerated() {
            let subject = rule.selector.subject
            if let id = subject.id {
                byID[id, default: []].append(index)
            } else if let name = subject.classes.first {
                byClass[Substring(name), default: []].append(index)
            } else if let tag = subject.tag {
                byTag[tag, default: []].append(index)
            } else {
                universal.append(index)
            }
            for compound in rule.selector.compounds {
                compoundCount += 1
                if !compound.attributes.isEmpty { usesAttributes = true }
                if let id = compound.id { referencedIDs.insert(id) }
                for pseudo in compound.pseudoClasses {
                    switch pseudo {
                    case .firstChild, .lastChild, .onlyChild: usesChildPositions = true
                    case .not(let arguments):
                        compoundCount += arguments.count
                        if arguments.contains(where: { !$0.attributes.isEmpty }) { usesAttributes = true }
                        referencedIDs.formUnion(arguments.compactMap(\.id))
                        if arguments.contains(where: { !$0.pseudoClasses.isEmpty }) { usesChildPositions = true }
                    case .root, .link: break
                    }
                }
            }
        }
        self.byID = byID
        self.byClass = byClass
        self.byTag = byTag
        self.universal = universal
        self.usesAttributes = usesAttributes
        self.usesChildPositions = usesChildPositions
        self.referencedIDs = referencedIDs
        let declarationCount = declarationBlocks.reduce(0) { $0 + $1.count }
        cost = 2 * size + 200 * compoundCount + 64 * declarationCount
    }

    /// Rules that may match `element`, by index, in no particular order (`limit` leaves out
    /// rules past a document's cap).
    func candidates(for element: CSSElement, limit: Int, into result: inout [Int]) {
        func add(_ indices: [Int]?) {
            guard let indices else { return }
            for index in indices where index < limit { result.append(index) }
        }
        if let id = element.id { add(byID[id]) }
        for (index, name) in element.classes.enumerated() where index < 64 && !element.classes[..<index].contains(name) {
            add(byClass[name])
        }
        add(byTag[element.name])
        add(universal)
    }

    // MARK: Text

    /// UTF-8 (a BOM is dropped), or UTF-16 with a BOM; damaged bytes become U+FFFD.
    static func decode(_ data: Data) -> String {
        if data.starts(with: [0xFE, 0xFF]) || data.starts(with: [0xFF, 0xFE]) {
            return String(data: data, encoding: .utf16) ?? ""
        }
        var text = String(decoding: data.prefix(maxTextSize + 4), as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
    }

    /// The text to parse and its `size`: whole when its size is at most `maxSize` and it is at
    /// most `maxTextSize` long, else cut after the last "}" that fits both, so no rule is cut
    /// in half. The insides of comments, strings and `url()` are not counted: they cost the
    /// parser little, and a font carried as a data URL must not crowd out the rules after it.
    static func truncated(_ text: String) -> (text: Substring, size: Int) {
        var scanner = SizeScanner()
        var cut: (offset: Int, size: Int)?
        var offset = 0
        var complete = true
        for byte in text.utf8 {
            guard offset < maxTextSize else {
                complete = false
                break
            }
            offset += 1
            let closesBlock = scanner.read(byte)
            guard scanner.size <= maxSize else {
                complete = false
                break
            }
            if closesBlock { cut = (offset, scanner.size) }
        }
        if complete { return (text[...], scanner.size) }
        guard let cut else { return ("", 0) }
        return (text[..<text.utf8.index(text.utf8.startIndex, offsetBy: cut.offset)], cut.size)
    }

    /// Follows style sheet text byte by byte far enough to tell what is inside a comment, a
    /// string or an unquoted `url()` (CSS Syntax §4.3), and counts the bytes outside them.
    private struct SizeScanner {
        private enum State {
            case normal, comment(afterStar: Bool), string(quote: UInt8), urlStart, url
        }

        private var state = State.normal
        private(set) var size = 0
        private var escaped = false
        private var escapedCR = false
        private var previous: UInt8 = 0x20
        /// How much of "url(" the last bytes were, case-insensitively, starting after a byte
        /// that ends any name.
        private var urlMatched = 0

        private static let urlBytes: [UInt8] = Array("url(".utf8)

        /// Reads the next byte; true when it is a "}" that closes a block.
        mutating func read(_ byte: UInt8) -> Bool {
            defer { previous = byte }
            switch state {
            case .comment(let afterStar):
                if afterStar, byte == UInt8(ascii: "/") {
                    state = .normal
                    size += 1
                    urlMatched = 0
                } else {
                    state = .comment(afterStar: byte == UInt8(ascii: "*"))
                }
                return false
            case .string(let quote):
                // The tokenizer reads CR LF, CR and FF as a newline, which ends a string unless
                // escaped (an escaped CR LF is one escaped newline).
                let afterEscapedCR = escapedCR
                escapedCR = false
                if escaped {
                    escaped = false
                    escapedCR = byte == 0x0D
                } else if afterEscapedCR, byte == 0x0A {
                    // The LF of an escaped CR LF.
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == quote || byte == 0x0A || byte == 0x0D || byte == 0x0C {
                    state = .normal
                    size += 1
                }
                return false
            case .urlStart:
                switch byte {
                case 0x20, 0x09, 0x0A, 0x0C, 0x0D:
                    break
                case UInt8(ascii: "\""), UInt8(ascii: "'"):
                    // url("..."): a function with a string.
                    size += 1
                    state = .string(quote: byte)
                case UInt8(ascii: ")"):
                    size += 1
                    state = .normal
                default:
                    state = .url
                    escaped = byte == UInt8(ascii: "\\")
                }
                return false
            case .url:
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: ")") {
                    state = .normal
                    size += 1
                }
                return false
            case .normal:
                size += 1
                if escaped {
                    escaped = false
                    urlMatched = 0
                    return false
                }
                let lowered = byte | 0x20
                if urlMatched == 3, byte == UInt8(ascii: "(") {
                    urlMatched = 0
                    state = .urlStart
                    return false
                } else if urlMatched > 0, urlMatched < 3, lowered == Self.urlBytes[urlMatched] {
                    urlMatched += 1
                } else {
                    urlMatched = lowered == UInt8(ascii: "u") && !Self.isNameByte(previous) ? 1 : 0
                }
                switch byte {
                case UInt8(ascii: "\\"):
                    escaped = true
                case UInt8(ascii: "*") where previous == UInt8(ascii: "/"):
                    // The "*" that opens a comment does not close it too ("/*/").
                    state = .comment(afterStar: false)
                case UInt8(ascii: "\""), UInt8(ascii: "'"):
                    state = .string(quote: byte)
                case UInt8(ascii: "}"):
                    return true
                default:
                    break
                }
                return false
            }
        }

        /// A byte that can be part of a CSS name (every byte of a non-ASCII character can).
        private static func isNameByte(_ byte: UInt8) -> Bool {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"), 0x80...0xFF:
                true
            default:
                false
            }
        }
    }

    // MARK: Media

    /// Media queries (Media Queries 4) answered as an e-reader on a screen: `all`, `screen` and
    /// Kindle's `amzn-kf8` hold; `print`, `amzn-mobi`, `amzn-et` and every other type do not.
    /// A query with a media feature (`(max-width: ...)`) is not answered and does not hold.
    /// An empty list holds.
    static func mediaMatches(_ tokens: ArraySlice<CSSToken>) -> Bool {
        let tokens = CSSDeclarationParser.trimmed(tokens)
        if tokens.isEmpty { return true }
        var query: [CSSToken] = []
        var depth = 0
        var queries: [[CSSToken]] = []
        for token in tokens {
            switch token {
            case .comma where depth == 0:
                queries.append(query)
                query = []
                continue
            case .function, .openParen, .openSquare: depth += 1
            case .closeParen, .closeSquare: depth = max(0, depth - 1)
            default: break
            }
            query.append(token)
        }
        queries.append(query)
        return queries.contains(where: queryMatches)
    }

    private static func queryMatches(_ tokens: [CSSToken]) -> Bool {
        let words = tokens.filter { !$0.isWhitespace }
        guard !words.isEmpty else { return false }
        // Any media feature: not answered.
        if words.contains(where: { if case .openParen = $0 { true } else if case .function = $0 { true } else { false } }) {
            return false
        }
        var index = 0
        var negated = false
        if case .ident(let word) = words[0] {
            switch word.lowercased() {
            case "not": negated = true; index = 1
            case "only": index = 1
            default: break
            }
        }
        guard index == words.count - 1, case .ident(let type) = words[index] else { return false }
        switch type.lowercased() {
        case "all", "screen", "amzn-kf8": return !negated
        case "print", "speech", "aural", "braille", "embossed", "handheld", "projection", "tty", "tv",
             "amzn-mobi", "amzn-et":
            return negated
        default:
            return false
        }
    }

    // MARK: Parser

    /// CSS Syntax §5, reduced to what a style sheet's rules need. Blocks are skipped by
    /// counting brackets, never by recursion, so nesting costs nothing.
    private struct Parser {
        let tokens: [CSSToken]
        var index = 0
        var rules: [Rule] = []
        var blocks: [[CSSDeclaration]] = []
        var imports: [String] = []
        /// `@import` is only honored before every other rule.
        var importsAllowed = true

        init(tokens: [CSSToken]) {
            self.tokens = tokens
        }

        mutating func parseTopLevel() {
            parseRules(until: tokens.count, nesting: 0, topLevel: true)
        }

        /// The rules in `index..<end`.
        mutating func parseRules(until end: Int, nesting: Int, topLevel: Bool) {
            while index < end, rules.count < CSSStyleSheet.maxRules {
                switch tokens[index] {
                case .whitespace, .cdo, .cdc, .semicolon:
                    index += 1
                case .atKeyword(let name):
                    index += 1
                    parseAtRule(name.lowercased(), end: end, nesting: nesting, topLevel: topLevel)
                case .closeCurly:
                    // A stray "}" at the top level: dropped with what precedes the next rule.
                    index += 1
                default:
                    importsAllowed = false
                    parseQualifiedRule(end: end)
                }
            }
            index = max(index, min(end, tokens.count))
        }

        /// Index of the "}" closing the block whose "{" is at `open`, or `end`.
        func blockEnd(from open: Int, end: Int) -> Int {
            var stack: [CSSToken] = []
            var position = open
            while position < end {
                switch tokens[position] {
                case .openCurly: stack.append(.closeCurly)
                case .openParen, .function: stack.append(.closeParen)
                case .openSquare: stack.append(.closeSquare)
                case .closeCurly, .closeParen, .closeSquare:
                    if stack.last == tokens[position] {
                        stack.removeLast()
                        if stack.isEmpty { return position }
                    }
                default: break
                }
                position += 1
            }
            return end
        }

        /// Where the prelude starting at `index` ends: at a top-level "{" or ";" (or `end`).
        func preludeEnd(end: Int, stopAtSemicolon: Bool) -> Int {
            var depth = 0
            var position = index
            while position < end {
                switch tokens[position] {
                case .openParen, .function, .openSquare: depth += 1
                case .closeParen, .closeSquare: depth = max(0, depth - 1)
                case .openCurly where depth == 0: return position
                case .semicolon where depth == 0 && stopAtSemicolon: return position
                default: break
                }
                position += 1
            }
            return end
        }

        mutating func parseQualifiedRule(end: Int) {
            let preludeEnd = preludeEnd(end: end, stopAtSemicolon: false)
            let prelude = tokens[index..<preludeEnd]
            guard preludeEnd < end else {
                // No block: not a rule.
                index = end
                return
            }
            let close = blockEnd(from: preludeEnd, end: end)
            let body = tokens[(preludeEnd + 1)..<close]
            index = min(close + 1, end)
            guard let selectors = CSSSelectorParser.parseList(prelude), !selectors.isEmpty else { return }
            let declarations = CSSDeclarationParser.parseBlock(body)
            guard !declarations.isEmpty else { return }
            blocks.append(declarations)
            for selector in selectors where rules.count < CSSStyleSheet.maxRules {
                rules.append(Rule(selector: selector, block: blocks.count - 1))
            }
        }

        mutating func parseAtRule(_ name: String, end: Int, nesting: Int, topLevel: Bool) {
            let preludeEnd = preludeEnd(end: end, stopAtSemicolon: true)
            let prelude = tokens[index..<preludeEnd]
            let hasBlock = preludeEnd < end && tokens[preludeEnd] == .openCurly
            let close = hasBlock ? blockEnd(from: preludeEnd, end: end) : preludeEnd
            defer { index = max(index, min(close + 1, end)) }

            switch name {
            case "charset":
                return
            case "import" where !hasBlock:
                guard topLevel, importsAllowed else { return }
                let parts = CSSDeclarationParser.components(CSSDeclarationParser.trimmed(prelude))
                guard let first = parts.first, let href = Self.importHref(first) else { return }
                if CSSStyleSheet.mediaMatches(Array(parts.dropFirst().joined())[...]) {
                    imports.append(href)
                }
            case "media" where hasBlock:
                importsAllowed = false
                guard nesting < CSSStyleSheet.maxNesting, CSSStyleSheet.mediaMatches(prelude) else { return }
                index = preludeEnd + 1
                parseRules(until: close, nesting: nesting + 1, topLevel: false)
            default:
                // @font-face, @page, @keyframes, @supports, @namespace and the rest.
                if name != "namespace", name != "layer" { importsAllowed = false }
            }
        }

        private static func importHref(_ part: ArraySlice<CSSToken>) -> String? {
            switch part.first {
            case .url(let href)?: return href
            case .string(let href)?: return href
            case .function(let name)? where name.lowercased() == "url":
                for token in part.dropFirst() {
                    if case .string(let href) = token { return href }
                }
                return nil
            default: return nil
            }
        }
    }
}

/// Parsed style sheets by name, for the converter's callers to keep one per book: each sheet
/// is then parsed once however many documents link it. Thread-safe.
public final class HTMLStylesheetCache: Sendable {
    private struct State {
        var sheets: [String: CSSStyleSheet?] = [:]
        var cost = 0
    }

    private let state = Mutex(State())

    /// Most memory the parsed sheets kept take (`CSSStyleSheet.cost`): a book needs a few
    /// sheets of some kilobytes, and one made to link many large ones gets them parsed again
    /// instead of held.
    static let maxCost = 8 * 1024 * 1024
    static let maxSheets = 256

    public init() {}

    /// The parsed sheet named `name`, parsed from `load()` the first time it is asked for;
    /// nil when `load` gives nothing.
    func sheet(named name: String, load: () -> Data?) -> CSSStyleSheet? {
        if let cached = state.withLock({ $0.sheets[name] }) { return cached }
        let parsed = load().map(CSSStyleSheet.init(data:))
        return state.withLock { state in
            if let existing = state.sheets[name] { return existing }
            let cost = parsed?.cost ?? 0
            guard state.cost + cost <= Self.maxCost, state.sheets.count < Self.maxSheets else { return parsed }
            state.sheets[name] = parsed
            state.cost += cost
            return parsed
        }
    }
}
