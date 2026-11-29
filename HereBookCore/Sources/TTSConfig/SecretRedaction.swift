import Foundation

/// Keeps secrets out of stored JSON. On import every secret found is swapped for a
/// placeholder; on explicit export each one goes back where it came from, so the secrets
/// of a config are its `ConfigSecrets` (the Keychain item) and nothing else.
///
/// Places looked at (the format has no schema, so this is a list, not a proof):
/// - members with a secret-looking name (`isSecretHeaderName`) in any object stored under a
///   key named "headers" or ending in "params", whatever the JSON type of the value;
/// - members with a secret-looking name anywhere else: their string value, and every string
///   at any depth below them, unless it is shorter than `shortestLooseSecret` (a switch:
///   `"useCookies": "1"`) or a web address (judged by the rules for URLs); numbers and
///   booleans there are switches and counts;
/// - in every string that is a URL: the password of `user:password@`, every path segment
///   that holds a key-shaped run (`containsKeyShapedRun`), and the values of secret-looking
///   query parameters;
/// - in every string that is a body: in one that is JSON, or JSON but for its placeholders
///   (it starts with `{` or `[` and ends with `}` or `]`), the string value of every
///   `"name": "value"` member with a secret-looking name; in a form body (`name=value`
///   pieces joined by `&`, no markup) the value of every piece with such a name; in either,
///   not shorter than `shortestLooseSecret`. Only the value text is replaced; the rest of
///   the string stays exactly as written. An "@dyn:" script is code, not a body.
///
/// Not found: a secret used as a member name, a number outside headers and params, a short
/// string under a secret-looking name outside them, a short secret without a telling name
/// or shape. `Storage` searches stored JSON once more before it writes it.
public enum SecretRedaction {
    /// Stands for the config's main secret (`ImportedCloudConfig.secret`).
    public static let placeholder = "{{HEREBOOK_SECRET}}"

    /// Stands for `ImportedCloudConfig.extraSecrets[number - 1]`.
    public static func placeholder(_ number: Int) -> String {
        "{{HEREBOOK_SECRET:\(number)}}"
    }

    static let azureKeyHeader = "ocp-apim-subscription-key"

    /// Header and parameter names that carry credentials. Case and surrounding whitespace
    /// are ignored.
    public static func isSecretHeaderName(_ name: String) -> Bool {
        let name = normalizedName(name)
        if ["key", "sig", "pwd", "auth"].contains(name) || name.hasSuffix("-key") || name.hasSuffix("_key") {
            return true
        }
        let markers = [
            "authorization", "apikey", "api-key", "api_key", "secret", "token", "password", "passwd", "cookie",
            "x-auth", "subscription", "session", "signature", "credential",
        ]
        return markers.contains { name.contains($0) }
    }

    static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// A string under a secret-looking name outside headers and params that is shorter
    /// than this is a switch or a count, not a secret.
    public static let shortestLooseSecret = 6

    /// A run of ASCII letters and digits this long with a digit among them is taken for a
    /// key: subscription keys, tokens and hashes are such runs, a voice name like
    /// "XiaoxiaoMultilingualNeural" is not. `DiagnosticLabel` refuses the same shape.
    public static let keyShapedRunLength = 20

    /// `text` holds a run of `keyShapedRunLength` or more ASCII letters and digits, with a
    /// digit in that run. Any other character ends a run.
    public static func containsKeyShapedRun<Text: StringProtocol>(_ text: Text) -> Bool {
        var run = 0
        var runHasDigit = false
        for scalar in text.unicodeScalars {
            let isDigit = (0x30...0x39).contains(scalar.value)
            let isLetter = (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
            guard isDigit || isLetter else {
                run = 0
                runHasDigit = false
                continue
            }
            run += 1
            runHasDigit = runHasDigit || isDigit
            if run >= keyShapedRunLength, runHasDigit { return true }
        }
        return false
    }

    /// `value` with every secret found replaced by a placeholder.
    public static func redacted(_ value: JSONValue) -> JSONValue {
        extract(value).redacted
    }

    struct Extraction {
        var redacted: JSONValue
        /// What the plain placeholder stands for.
        var primary: String?
        /// What the numbered placeholders stand for, in order.
        var others: [JSONValue]
    }

    /// The main secret is the Azure key header of the first step, else that header at config
    /// level, else the first scalar header secret (sorted keys, array order). Values that are
    /// already placeholders are left alone, so stored JSON can be run through this again.
    static func extract(_ value: JSONValue) -> Extraction {
        // First pass: find every secret. The walk is deterministic, so the second pass meets
        // the same ones in the same order.
        var found: [Occurrence] = []
        var existing = ExistingPlaceholders()
        _ = walk(value, path: [], context: .other, existing: &existing) { occurrence in
            found.append(occurrence)
            return nil
        }

        var primaryIndex: Int?
        if !existing.plain {
            let stepHeaders = ["ttsHandles", "#0", "httpConfigs", "headers"]
            let topHeaders = ["httpConfigs", "headers"]
            func azureKey(in container: [String]) -> Int? {
                found.lastIndex { $0.isHeader && $0.container == container && $0.name == azureKeyHeader && $0.scalarText != nil }
            }
            primaryIndex = azureKey(in: stepHeaders) ?? azureKey(in: topHeaders)
                ?? found.firstIndex { $0.isHeader && $0.scalarText != nil }
        }

        var index = 0
        var number = existing.highestNumber
        var others: [JSONValue] = []
        var ignored = ExistingPlaceholders()
        let redacted = walk(value, path: [], context: .other, existing: &ignored) { occurrence in
            defer { index += 1 }
            if index == primaryIndex { return placeholder }
            number += 1
            others.append(occurrence.value)
            return placeholder(number)
        }
        // Numbers continue after any already in the document. The gap is filled with the
        // placeholders themselves, so `others[n - 1]` always matches placeholder n.
        let padding = (0..<existing.highestNumber).map { JSONValue.string(placeholder($0 + 1)) }
        return Extraction(
            redacted: redacted,
            primary: primaryIndex.flatMap { found[$0].scalarText },
            others: others.isEmpty ? [] : padding + others)
    }

    /// Puts secrets back: `primary` for the plain placeholder, `others[n - 1]` for number n.
    /// A placeholder with nothing to put back stays.
    static func reinserting(primary: String?, others: [JSONValue], into value: JSONValue) -> JSONValue {
        switch value {
        case let .array(items):
            return .array(items.map { reinserting(primary: primary, others: others, into: $0) })
        case let .object(members):
            return .object(members.mapValues { reinserting(primary: primary, others: others, into: $0) })
        case let .string(text):
            if text == placeholder { return primary.map(JSONValue.string) ?? value }
            guard text.contains(numberedPrefix) else { return value }
            if let number = placeholderNumber(text) {
                return others.indices.contains(number - 1) ? others[number - 1] : value
            }
            // Placeholders inside a longer string (a URL).
            var result = text
            for (offset, secret) in others.enumerated() {
                guard let secretText = secret.stringValue else { continue }
                result = result.replacingOccurrences(of: placeholder(offset + 1), with: secretText)
            }
            return .string(result)
        default:
            return value
        }
    }

    // MARK: - Walk

    private struct Occurrence {
        var isHeader: Bool
        /// Lowercased, trimmed member or query-parameter name.
        var name: String
        /// Keys from the root to the object holding the secret; array positions as "#n".
        var container: [String]
        var value: JSONValue

        /// The secret as trimmed text when it is a non-empty scalar.
        var scalarText: String? {
            switch value {
            case .string, .int, .double:
                let text = (value.looseString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            default:
                return nil
            }
        }
    }

    private struct ExistingPlaceholders {
        var plain = false
        var highestNumber = 0

        mutating func note(_ text: String) {
            if text == placeholder { plain = true }
            var rest = Substring(text)
            while let start = rest.range(of: numberedPrefix) {
                let digits = rest[start.upperBound...].prefix { $0.isASCII && $0.isNumber }
                highestNumber = max(highestNumber, Int(digits) ?? 0)
                rest = rest[start.upperBound...]
            }
        }
    }

    private enum Context {
        /// Inside an object stored under "headers": a secret-looking member is a secret
        /// whatever its type.
        case headers
        /// Inside an object stored under a key that ends in "params": the same.
        case params
        /// At any depth below a secret-looking member elsewhere: every string that could
        /// be a secret is one (`isLooseSecret`).
        case underSecretName
        case other
    }

    private static let numberedPrefix = "{{HEREBOOK_SECRET:"

    private static func placeholderNumber(_ text: String) -> Int? {
        guard text.hasPrefix(numberedPrefix), text.hasSuffix("}}") else { return nil }
        let digits = text.dropFirst(numberedPrefix.count).dropLast(2)
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(digits), number > 0 else {
            return nil
        }
        return number
    }

    private static func isPlaceholder(_ text: String) -> Bool {
        text == placeholder || placeholderNumber(text) != nil
    }

    /// Holds a stand-in of HereBook's anywhere in it: a placeholder of this type, or the
    /// marker `Storage` leaves where it removed a value for good. It was redacted before.
    private static func holdsPlaceholder<Text: StringProtocol>(_ text: Text) -> Bool {
        text.contains("{{HEREBOOK_")
    }

    /// A string outside headers and params that is taken for a secret by its name alone:
    /// long enough, not redacted before, and not a web address (whose parts the URL rules
    /// judge).
    private static func isLooseSecret<Text: StringProtocol>(_ text: Text) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).count >= shortestLooseSecret
            && !holdsPlaceholder(text) && urlSchemeEnd(String(text)) == nil
    }

    /// Rebuilds `value`, asking `replace` for the placeholder of each secret met. A nil answer
    /// leaves the secret in place (used by the collecting pass).
    private static func walk(
        _ value: JSONValue, path: [String], context: Context, existing: inout ExistingPlaceholders,
        replace: (Occurrence) -> String?
    ) -> JSONValue {
        switch value {
        case let .array(items):
            var result: [JSONValue] = []
            result.reserveCapacity(items.count)
            let inner: Context = context == .underSecretName ? .underSecretName : .other
            for (index, item) in items.enumerated() {
                result.append(walk(item, path: path + ["#\(index)"], context: inner, existing: &existing, replace: replace))
            }
            return .array(result)

        case let .object(members):
            var result: [String: JSONValue] = [:]
            for key in members.keys.sorted() {
                guard let member = members[key] else { continue }
                let name = normalizedName(key)
                let isSecretName = isSecretHeaderName(key)
                if context == .headers || context == .params, isSecretName, holdsSomething(member) {
                    if case let .string(text) = member, isPlaceholder(text) {
                        existing.note(text)
                        result[key] = member
                    } else {
                        let occurrence = Occurrence(isHeader: context == .headers, name: name, container: path, value: member)
                        result[key] = replace(occurrence).map(JSONValue.string) ?? member
                    }
                    continue
                }
                let inner: Context = if name == "headers" {
                    .headers
                } else if name.hasSuffix("params") {
                    .params
                } else if isSecretName || context == .underSecretName {
                    .underSecretName
                } else {
                    .other
                }
                result[key] = walk(member, path: path + [key], context: inner, existing: &existing, replace: replace)
            }
            return .object(result)

        case let .string(text):
            existing.note(text)
            if context == .underSecretName, isLooseSecret(text) {
                let occurrence = Occurrence(
                    isHeader: false, name: path.last.map(normalizedName) ?? "", container: Array(path.dropLast()), value: value)
                return replace(occurrence).map(JSONValue.string) ?? value
            }
            if urlSchemeEnd(text) != nil {
                return .string(redactingURL(text, path: path, replace: replace))
            }
            return .string(redactingBody(text, path: path, replace: replace))

        default:
            return value
        }
    }

    /// Empty strings, empty containers, booleans and null are not secrets.
    private static func holdsSomething(_ value: JSONValue) -> Bool {
        switch value {
        case let .string(text): !text.isEmpty
        case .int, .double: true
        case let .array(items): !items.isEmpty
        case let .object(members): !members.isEmpty
        case .bool, .null: false
        }
    }

    /// Where the scheme of a URL ends ("://"), when `text` starts with one.
    private static func urlSchemeEnd(_ text: String) -> Range<String.Index>? {
        guard let schemeEnd = text.range(of: "://"),
              text[..<schemeEnd.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                  .range(of: #"^[A-Za-z][A-Za-z0-9+.\-]*$"#, options: .regularExpression) != nil else {
            return nil
        }
        return schemeEnd
    }

    /// Works on the text, not on parsed components, so everything but the secret values stays
    /// exactly as written (templates in URLs are not valid URLs). In order: the password,
    /// the path segments, the query.
    private static func redactingURL(_ text: String, path: [String], replace: (Occurrence) -> String?) -> String {
        guard let schemeEnd = urlSchemeEnd(text) else { return text }
        let afterScheme = text[schemeEnd.upperBound...]
        let authorityEnd = afterScheme.firstIndex { "/?#".contains($0) } ?? text.endIndex
        var authority = String(text[schemeEnd.upperBound..<authorityEnd])
        if let at = authority.lastIndex(of: "@"), let colon = authority[..<at].firstIndex(of: ":") {
            let password = String(authority[authority.index(after: colon)..<at])
            if !password.isEmpty, !holdsPlaceholder(password) {
                let occurrence = Occurrence(isHeader: false, name: "password", container: path, value: .string(password))
                if let substitute = replace(occurrence) {
                    authority.replaceSubrange(authority.index(after: colon)..<at, with: substitute)
                }
            }
        }

        let rest = text[authorityEnd...]
        let pathEnd = rest.firstIndex { "?#".contains($0) } ?? rest.endIndex
        let segments = rest[..<pathEnd].split(separator: "/", omittingEmptySubsequences: false).map { segment -> String in
            guard containsKeyShapedRun(segment), !holdsPlaceholder(segment) else { return String(segment) }
            let occurrence = Occurrence(isHeader: false, name: "path", container: path, value: .string(String(segment)))
            return replace(occurrence) ?? String(segment)
        }

        var tail = String(rest[pathEnd...])
        if tail.hasPrefix("?") {
            let queryEnd = tail.firstIndex(of: "#") ?? tail.endIndex
            let pieces = tail[tail.index(after: tail.startIndex)..<queryEnd].split(separator: "&", omittingEmptySubsequences: false)
            let redactedPieces = pieces.map { piece -> String in
                guard let equals = piece.firstIndex(of: "=") else { return String(piece) }
                let rawName = String(piece[..<equals])
                let secret = String(piece[piece.index(after: equals)...])
                let name = rawName.removingPercentEncoding ?? rawName
                guard isSecretHeaderName(name), !secret.isEmpty, !holdsPlaceholder(secret) else { return String(piece) }
                let occurrence = Occurrence(isHeader: false, name: normalizedName(name), container: path, value: .string(secret))
                guard let substitute = replace(occurrence) else { return String(piece) }
                return rawName + "=" + substitute
            }
            tail = "?" + redactedPieces.joined(separator: "&") + tail[queryEnd...]
        }
        return text[..<schemeEnd.upperBound] + authority + segments.joined(separator: "/") + tail
    }

    /// A string that is a request body (see the type): the values of its secret-looking
    /// members or pieces, replaced in the text. Anything else is returned as it is.
    private static func redactingBody(_ text: String, path: [String], replace: (Occurrence) -> String?) -> String {
        guard !DynScript.isScript(text) else { return text }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first, let last = trimmed.last, "{[".contains(first), "}]".contains(last) {
            return redactingJSONMembers(text, path: path, replace: replace)
        }
        if text.contains("="), !text.contains("<") {
            return redactingFormPieces(text, path: path, replace: replace)
        }
        return text
    }

    /// `"name": "value"` with a secret-looking name, in text that is JSON or nearly so.
    private static func redactingJSONMembers(_ text: String, path: [String], replace: (Occurrence) -> String?) -> String {
        let member = /"([^"\\]{1,64})"(\s*:\s*)"((?:[^"\\]|\\.)*)"/
        return text.replacing(member) { match in
            let value = String(match.3)
            guard isSecretHeaderName(String(match.1)), isLooseSecret(value) else { return String(match.0) }
            let occurrence = Occurrence(isHeader: false, name: normalizedName(String(match.1)), container: path, value: .string(value))
            guard let substitute = replace(occurrence) else { return String(match.0) }
            return "\"\(match.1)\"\(match.2)\"\(substitute)\""
        }
    }

    /// `name=value` pieces joined by `&`, with a secret-looking name: the name is what
    /// precedes "=" in the piece, back to the first character that cannot be in a name.
    private static func redactingFormPieces(_ text: String, path: [String], replace: (Occurrence) -> String?) -> String {
        let pieces = text.split(separator: "&", omittingEmptySubsequences: false).map { piece -> String in
            guard let equals = piece.firstIndex(of: "=") else { return String(piece) }
            let name = String(piece[..<equals].reversed().prefix(while: isNameCharacter).reversed())
            let value = String(piece[piece.index(after: equals)...])
            guard !name.isEmpty, isSecretHeaderName(name), isLooseSecret(value) else { return String(piece) }
            let occurrence = Occurrence(isHeader: false, name: normalizedName(name), container: path, value: .string(value))
            guard let substitute = replace(occurrence) else { return String(piece) }
            return piece[...equals] + substitute
        }
        return pieces.joined(separator: "&")
    }

    private static func isNameCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || "_-.[]".contains(character))
    }
}
