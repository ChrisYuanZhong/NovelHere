import Foundation

/// What selectors look at in one element. Built once per element while a document is walked.
struct CSSElement: Sendable {
    /// Lowercased local name.
    var name: String
    var id: String?
    /// Case-sensitive, as in HTML's standards mode. At most `maxClasses`.
    var classes: [Substring]
    /// Lowercased names, at most `maxAttributes`. Gathered only when some rule has an
    /// attribute selector. A value longer than `maxAttributeValueLength` is nil: only
    /// `[name]` tests it.
    var attributes: [(name: String, value: String?)] = []
    var isFirstChild = true
    var isLastChild = true
    var isRoot = false
    /// `a`, `area` or `link` with an href.
    var isLink = false

    /// What one element shows selectors: real elements have a few classes and attributes
    /// with short values, and these bound what one test costs.
    static let maxClasses = 64
    static let maxAttributes = 64
    static let maxAttributeValueLength = 4096
}

/// `[name]`, `[name=value]` and the other attribute tests of Selectors 4 §6. Values are
/// compared as UTF-8 bytes (code point by code point), ASCII case-insensitively with `i`.
struct CSSAttributeSelector: Sendable {
    enum Test: Sendable { case exists, equals, includes, dashMatch, prefix, suffix, substring }
    var name: String
    var test: Test
    var value: String
    var caseInsensitive: Bool
    /// `value`'s bytes, ASCII-lowercased with `i`.
    private let bytes: [UInt8]

    /// Longest value a selector tests for (real ones are words and short paths); a selector
    /// with a longer one is dropped.
    static let maxValueLength = 128

    init(name: String, test: Test, value: String, caseInsensitive: Bool) {
        self.name = name
        self.test = test
        self.value = value
        self.caseInsensitive = caseInsensitive
        bytes = caseInsensitive ? value.utf8.map(Self.folded) : Array(value.utf8)
    }

    /// Spends steps of `budget` by the bytes it compares: one per 64, and for `*=` one more
    /// per 1,024 pairs of bytes the search may compare.
    func matches(_ element: CSSElement, budget: inout Int) -> Bool {
        guard let attribute = element.attributes.first(where: { $0.name == name }) else { return false }
        if test == .exists { return true }
        guard let actual = attribute.value else { return false }
        let utf8 = actual.utf8
        budget -= (utf8.count + bytes.count) / 64
        if test == .substring { budget -= utf8.count * bytes.count / 1024 }
        if let result = utf8.withContiguousStorageIfAvailable({ matches($0) }) { return result }
        return Array(utf8).withUnsafeBufferPointer { matches($0) }
    }

    private func matches(_ have: UnsafeBufferPointer<UInt8>) -> Bool {
        let want = bytes
        switch test {
        case .exists:
            return true
        case .equals:
            return have.count == want.count && equal(have, from: 0, want)
        case .includes:
            // Whitespace-separated words, one of them the value (which has no whitespace).
            guard !want.isEmpty, !want.contains(where: Self.isWhitespace) else { return false }
            var start = 0
            while start < have.count {
                while start < have.count, Self.isWhitespace(have[start]) { start += 1 }
                var end = start
                while end < have.count, !Self.isWhitespace(have[end]) { end += 1 }
                if end - start == want.count, end > start, equal(have, from: start, want) { return true }
                start = end
            }
            return false
        case .dashMatch:
            guard have.count >= want.count, equal(have, from: 0, want) else { return false }
            return have.count == want.count || have[want.count] == UInt8(ascii: "-")
        case .prefix:
            return !want.isEmpty && have.count >= want.count && equal(have, from: 0, want)
        case .suffix:
            return !want.isEmpty && have.count >= want.count && equal(have, from: have.count - want.count, want)
        case .substring:
            guard !want.isEmpty, have.count >= want.count else { return false }
            for start in 0...(have.count - want.count) where equal(have, from: start, want) { return true }
            return false
        }
    }

    /// `have[start...]` begins with `want`, which fits in it.
    private func equal(_ have: UnsafeBufferPointer<UInt8>, from start: Int, _ want: [UInt8]) -> Bool {
        for index in want.indices {
            let byte = caseInsensitive ? Self.folded(have[start + index]) : have[start + index]
            if byte != want[index] { return false }
        }
        return true
    }

    private static func folded(_ byte: UInt8) -> UInt8 {
        byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") ? byte | 0x20 : byte
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0C || byte == 0x0D
    }
}

/// The pseudo-classes a static page can answer. Everything that depends on interaction or
/// on counting siblings is not supported, and a selector that uses it is dropped.
indirect enum CSSPseudoClass: Sendable {
    case firstChild, lastChild, onlyChild, root, link
    /// `:not(a, .b)`: compound selectors only.
    case not([CSSCompoundSelector])
}

/// A sequence of simple selectors with no combinator: `p.note#x[lang]:first-child`.
struct CSSCompoundSelector: Sendable {
    /// Lowercased; nil for any element.
    var tag: String?
    var id: String?
    var classes: [String] = []
    var attributes: [CSSAttributeSelector] = []
    var pseudoClasses: [CSSPseudoClass] = []

    var isEmpty: Bool { tag == nil && id == nil && classes.isEmpty && attributes.isEmpty && pseudoClasses.isEmpty }

    /// Selectors 4 §17: ids, then classes, attributes and pseudo-classes, then types.
    var specificity: (ids: Int, classes: Int, types: Int) {
        var result = (ids: id == nil ? 0 : 1, classes: classes.count + attributes.count, types: tag == nil ? 0 : 1)
        for pseudo in pseudoClasses {
            if case .not(let arguments) = pseudo {
                let most = arguments.map(\.specificity).max { CSSSelector.pack($0) < CSSSelector.pack($1) }
                if let most {
                    result.ids += most.ids
                    result.classes += most.classes
                    result.types += most.types
                }
            } else {
                result.classes += 1
            }
        }
        return result
    }

    /// Every attribute test and every `:not()` argument spends a step of `budget` (and an
    /// attribute test one per 64 bytes it compares); once it is spent, nothing matches.
    func matches(_ element: CSSElement, budget: inout Int) -> Bool {
        if let tag, tag != element.name { return false }
        if let id, id != element.id { return false }
        for name in classes where !element.classes.contains(where: { $0 == name }) { return false }
        for attribute in attributes {
            budget -= 1
            let matched = attribute.matches(element, budget: &budget)
            guard budget > 0, matched else { return false }
        }
        for pseudo in pseudoClasses {
            switch pseudo {
            case .firstChild: if !element.isFirstChild { return false }
            case .lastChild: if !element.isLastChild { return false }
            case .onlyChild: if !(element.isFirstChild && element.isLastChild) { return false }
            case .root: if !element.isRoot { return false }
            case .link: if !element.isLink { return false }
            case .not(let arguments):
                for argument in arguments {
                    budget -= 1
                    let matched = argument.matches(element, budget: &budget)
                    // A test cut off by the budget proves nothing: no match.
                    guard budget > 0, !matched else { return false }
                }
            }
        }
        return true
    }
}

/// A complex selector: compounds joined by descendant (" ") and child (">") combinators.
struct CSSSelector: Sendable {
    enum Combinator: Sendable { case descendant, child }

    /// Left to right; never empty.
    let compounds: [CSSCompoundSelector]
    /// `combinators[i]` joins `compounds[i]` and `compounds[i + 1]`.
    let combinators: [Combinator]
    /// Packed (ids, classes, types), comparable as one number.
    let specificity: Int

    /// Longest chain kept; a longer one is dropped.
    static let maxCompounds = 32
    /// Most arguments of one `:not()`; a selector with more is dropped.
    static let maxNotArguments = 32
    /// Steps one match may take. Descendant combinators backtrack; a selector built to make
    /// that explode gives up (and does not match) instead of stalling the import.
    static let matchBudget = 4096

    var subject: CSSCompoundSelector { compounds[compounds.count - 1] }

    static func pack(_ value: (ids: Int, classes: Int, types: Int)) -> Int {
        min(value.ids, 999) * 1_000_000 + min(value.classes, 999) * 1000 + min(value.types, 999)
    }

    /// True when the last element of `path` (its ancestors before it, the root first) matches.
    func matches(_ path: [CSSElement]) -> Bool {
        var budget = Int.max
        return matches(path, budget: &budget)
    }

    /// As `matches(_:)`, spending steps from `budget` (a document's): once it is spent,
    /// nothing matches any more.
    func matches(_ path: [CSSElement], budget: inout Int) -> Bool {
        guard !path.isEmpty, budget > 0 else { return false }
        var steps = min(budget, Self.matchBudget)
        let start = steps
        let result = match(compounds.count - 1, path.count - 1, path, &steps)
        budget -= start - steps
        return result
    }

    private func match(_ compound: Int, _ element: Int, _ path: [CSSElement], _ budget: inout Int) -> Bool {
        budget -= 1
        guard budget > 0, compounds[compound].matches(path[element], budget: &budget), budget > 0 else { return false }
        if compound == 0 { return true }
        switch combinators[compound - 1] {
        case .child:
            return element > 0 && match(compound - 1, element - 1, path, &budget)
        case .descendant:
            var ancestor = element - 1
            while ancestor >= 0, budget > 0 {
                if match(compound - 1, ancestor, path, &budget) { return true }
                ancestor -= 1
            }
            return false
        }
    }
}

// MARK: Parsing

enum CSSSelectorParser {
    enum Outcome {
        case selector(CSSSelector)
        /// Valid CSS this engine does not evaluate (`:hover`, `::before`, `a + b`): the
        /// selector is dropped, and the others in its list are kept.
        case unsupported
        /// Not a selector at all: the whole rule is dropped, as CSS drops it.
        case invalid
    }

    /// A rule's prelude: nil when the list is invalid, else the supported selectors.
    static func parseList(_ tokens: ArraySlice<CSSToken>) -> [CSSSelector]? {
        var selectors: [CSSSelector] = []
        for part in split(tokens) {
            switch parse(part) {
            case .selector(let selector): selectors.append(selector)
            case .unsupported: continue
            case .invalid: return nil
            }
        }
        return selectors
    }

    /// Splits on top-level commas.
    private static func split(_ tokens: ArraySlice<CSSToken>) -> [ArraySlice<CSSToken>] {
        var parts: [ArraySlice<CSSToken>] = []
        var start = tokens.startIndex
        var depth = 0
        for index in tokens.indices {
            switch tokens[index] {
            case .function, .openParen, .openSquare: depth += 1
            case .closeParen, .closeSquare: depth = max(0, depth - 1)
            case .comma where depth == 0:
                parts.append(tokens[start..<index])
                start = index + 1
            default: break
            }
        }
        parts.append(tokens[start..<tokens.endIndex])
        return parts
    }

    static func parse(_ tokens: ArraySlice<CSSToken>) -> Outcome {
        let tokens = CSSDeclarationParser.trimmed(tokens)
        guard !tokens.isEmpty else { return .invalid }
        var compounds: [CSSCompoundSelector] = []
        var combinators: [CSSSelector.Combinator] = []
        var index = tokens.startIndex
        var unsupported = false

        while index < tokens.endIndex {
            switch parseCompound(tokens, &index, insideNot: false) {
            case .invalid: return .invalid
            // The selector is dropped whatever follows.
            case .unsupported: return .unsupported
            case .compound(let compound): compounds.append(compound)
            }
            // A combinator, or the end.
            var sawSpace = false
            while index < tokens.endIndex, tokens[index] == .whitespace {
                sawSpace = true
                index += 1
            }
            guard index < tokens.endIndex else { break }
            switch tokens[index] {
            case .delim(">"):
                combinators.append(.child)
                index += 1
            case .delim("+"), .delim("~"):
                // Sibling combinators are not evaluated.
                unsupported = true
                combinators.append(.descendant)
                index += 1
            case .delim("|") where index + 1 < tokens.endIndex && tokens[index + 1] == .delim("|"):
                return .unsupported
            default:
                guard sawSpace else { return .invalid }
                combinators.append(.descendant)
            }
            while index < tokens.endIndex, tokens[index] == .whitespace { index += 1 }
            guard index < tokens.endIndex else { return .invalid }
        }
        if unsupported { return .unsupported }
        guard !compounds.isEmpty, compounds.count == combinators.count + 1 else { return .invalid }
        guard compounds.count <= CSSSelector.maxCompounds else { return .unsupported }
        let total = compounds.reduce((ids: 0, classes: 0, types: 0)) { sum, compound in
            let value = compound.specificity
            return (sum.ids + value.ids, sum.classes + value.classes, sum.types + value.types)
        }
        return .selector(CSSSelector(compounds: compounds, combinators: combinators, specificity: CSSSelector.pack(total)))
    }

    private enum CompoundOutcome {
        case compound(CSSCompoundSelector)
        case unsupported
        case invalid
    }

    /// One compound selector, starting at `index`, which it leaves after it. `insideNot`: it
    /// is an argument of `:not()`, where another `:not()` is not supported (and is not
    /// parsed, so nesting never deepens the recursion).
    private static func parseCompound(
        _ tokens: ArraySlice<CSSToken>, _ index: inout Int, insideNot: Bool
    ) -> CompoundOutcome {
        var compound = CSSCompoundSelector()
        var unsupported = false
        var first = true

        func at(_ offset: Int) -> CSSToken? {
            index + offset < tokens.endIndex ? tokens[index + offset] : nil
        }

        loop: while let token = at(0) {
            switch token {
            case .ident(let name) where first:
                if at(1) == .delim("|") { return .unsupported }   // namespace prefix
                compound.tag = name.lowercased()
                index += 1
            case .delim("*") where first:
                if at(1) == .delim("|") { return .unsupported }
                index += 1
            case .delim("|") where first:
                return .unsupported
            case .hash(let name, let isIdentifier):
                guard isIdentifier else { return .invalid }
                if compound.id != nil, compound.id != name { unsupported = true }   // never matches
                compound.id = name
                index += 1
            case .delim("."):
                guard case .ident(let name)? = at(1) else { return .invalid }
                compound.classes.append(name)
                index += 2
            case .openSquare:
                guard let close = tokens[index...].firstIndex(of: .closeSquare) else { return .invalid }
                switch parseAttribute(tokens[(index + 1)..<close]) {
                case .some(.some(let attribute)): compound.attributes.append(attribute)
                case .some(.none): unsupported = true
                case .none: return .invalid
                }
                index = close + 1
            case .colon:
                index += 1
                if at(0) == .colon {
                    // A pseudo-element.
                    index += 1
                    guard let next = at(0) else { return .invalid }
                    switch next {
                    case .ident: index += 1
                    case .function:
                        guard skipFunction(tokens, &index) else { return .invalid }
                    default: return .invalid
                    }
                    unsupported = true
                    first = false
                    continue loop
                }
                switch at(0) {
                case .ident(let raw)?:
                    index += 1
                    switch pseudoClass(raw.lowercased()) {
                    case .some(.some(let pseudo)): compound.pseudoClasses.append(pseudo)
                    case .some(.none): unsupported = true
                    case .none: return .invalid
                    }
                case .function(let raw)?:
                    let name = raw.lowercased()
                    let start = index + 1
                    guard skipFunction(tokens, &index) else { return .invalid }
                    if name == "not", insideNot {
                        unsupported = true
                    } else if name == "not" {
                        let arguments = tokens[start..<(index - 1)]
                        guard let list = parseCompoundList(arguments) else {
                            unsupported = true
                            first = false
                            continue loop
                        }
                        compound.pseudoClasses.append(.not(list))
                    } else if knownFunctionalPseudoClasses.contains(name) {
                        unsupported = true
                    } else {
                        return .invalid
                    }
                default:
                    return .invalid
                }
            default:
                break loop
            }
            first = false
        }
        if first { return .invalid }
        return unsupported ? .unsupported : .compound(compound)
    }

    /// Steps over a function token and its arguments; false when it never closes.
    private static func skipFunction(_ tokens: ArraySlice<CSSToken>, _ index: inout Int) -> Bool {
        var depth = 0
        while index < tokens.endIndex {
            switch tokens[index] {
            case .function, .openParen: depth += 1
            case .closeParen: depth -= 1
            default: break
            }
            index += 1
            if depth == 0 { return true }
        }
        return false
    }

    /// `:not()`'s argument: at most `maxNotArguments` compound selectors (no combinators, no
    /// nesting).
    private static func parseCompoundList(_ tokens: ArraySlice<CSSToken>) -> [CSSCompoundSelector]? {
        let parts = split(tokens)
        guard parts.count <= CSSSelector.maxNotArguments else { return nil }
        var list: [CSSCompoundSelector] = []
        for part in parts {
            let part = CSSDeclarationParser.trimmed(part)
            var index = part.startIndex
            guard case .compound(let compound) = parseCompound(part, &index, insideNot: true), index == part.endIndex
            else { return nil }
            list.append(compound)
        }
        return list.isEmpty ? nil : list
    }

    /// nil: invalid; .some(nil): valid but not supported.
    private static func parseAttribute(_ tokens: ArraySlice<CSSToken>) -> CSSAttributeSelector?? {
        let parts = tokens.filter { !$0.isWhitespace }
        guard case .ident(let rawName)? = parts.first else {
            // `[*|x]`, `[ns|x]`: namespaces are not supported.
            return parts.contains(.delim("|")) ? .some(nil) : nil
        }
        let name = rawName.lowercased()
        if parts.count == 1 { return CSSAttributeSelector(name: name, test: .exists, value: "", caseInsensitive: false) }
        if parts.count >= 2, parts[1] == .delim("|"), parts.count < 3 || parts[2] != .delim("=") { return .some(nil) }
        var rest = parts.dropFirst()
        let test: CSSAttributeSelector.Test
        switch rest.first {
        case .delim("=")?:
            test = .equals
            rest = rest.dropFirst()
        case .delim(let symbol)? where rest.dropFirst().first == .delim("="):
            switch symbol {
            case "~": test = .includes
            case "|": test = .dashMatch
            case "^": test = .prefix
            case "$": test = .suffix
            case "*": test = .substring
            default: return nil
            }
            rest = rest.dropFirst(2)
        default:
            return nil
        }
        let value: String
        switch rest.first {
        case .ident(let word)?: value = word
        case .string(let word)?: value = word
        default: return nil
        }
        rest = rest.dropFirst()
        var caseInsensitive = false
        if case .ident(let flag)? = rest.first {
            switch flag.lowercased() {
            case "i": caseInsensitive = true
            case "s": break
            default: return nil
            }
            rest = rest.dropFirst()
        }
        guard rest.isEmpty else { return nil }
        if value.utf8.count > CSSAttributeSelector.maxValueLength { return .some(nil) }
        return CSSAttributeSelector(name: name, test: test, value: value, caseInsensitive: caseInsensitive)
    }

    /// nil: unknown (the rule is invalid); .some(nil): known but not evaluated.
    private static func pseudoClass(_ name: String) -> CSSPseudoClass?? {
        switch name {
        case "first-child": return .firstChild
        case "last-child": return .lastChild
        case "only-child": return .onlyChild
        case "root": return .root
        case "link", "any-link": return .link
        // CSS 2 wrote these pseudo-elements with one colon.
        case "before", "after", "first-line", "first-letter": return .some(nil)
        default:
            if knownPseudoClasses.contains(name) || name.hasPrefix("-") { return .some(nil) }
            return nil
        }
    }

    private static let knownPseudoClasses: Set<String> = [
        "visited", "hover", "active", "focus", "focus-visible", "focus-within", "target", "target-within",
        "checked", "disabled", "enabled", "indeterminate", "default", "required", "optional", "valid", "invalid",
        "in-range", "out-of-range", "read-only", "read-write", "placeholder-shown", "empty", "first-of-type",
        "last-of-type", "only-of-type", "scope", "defined", "fullscreen", "playing", "paused", "local-link",
        "blank", "user-invalid", "autofill", "modal", "open", "closed", "current", "past", "future",
    ]

    private static let knownFunctionalPseudoClasses: Set<String> = [
        "nth-child", "nth-last-child", "nth-of-type", "nth-last-of-type", "lang", "dir", "is", "where", "has",
        "matches", "-webkit-any", "-moz-any", "host", "host-context", "state", "current",
    ]
}
