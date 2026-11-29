import Foundation

/// Keeps secrets out of stored JSON. On import every secret found is swapped for a
/// placeholder; on explicit export each one goes back where it came from.
///
/// Places looked at (the format has no schema, so this is a list, not a proof):
/// - members with a secret-looking name in any object stored under a key named "headers" or
///   ending in "params", whatever the JSON type of the value;
/// - in every string that is a URL: the password of `user:password@` and the values of
///   secret-looking query parameters.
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
        case headers, params, other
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
            for (index, item) in items.enumerated() {
                result.append(walk(item, path: path + ["#\(index)"], context: .other, existing: &existing, replace: replace))
            }
            return .array(result)

        case let .object(members):
            var result: [String: JSONValue] = [:]
            for key in members.keys.sorted() {
                guard let member = members[key] else { continue }
                let name = normalizedName(key)
                if context != .other, isSecretHeaderName(key), holdsSomething(member) {
                    if case let .string(text) = member, isPlaceholder(text) {
                        existing.note(text)
                        result[key] = member
                    } else {
                        let occurrence = Occurrence(isHeader: context == .headers, name: name, container: path, value: member)
                        result[key] = replace(occurrence).map(JSONValue.string) ?? member
                    }
                    continue
                }
                let inner: Context = name == "headers" ? .headers : name.hasSuffix("params") ? .params : .other
                result[key] = walk(member, path: path + [key], context: inner, existing: &existing, replace: replace)
            }
            return .object(result)

        case let .string(text):
            existing.note(text)
            return .string(redactingURL(text, path: path, existing: &existing, replace: replace))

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

    /// Works on the text, not on parsed components, so everything but the secret values stays
    /// exactly as written (templates in URLs are not valid URLs).
    private static func redactingURL(
        _ text: String, path: [String], existing: inout ExistingPlaceholders, replace: (Occurrence) -> String?
    ) -> String {
        guard let schemeEnd = text.range(of: "://"),
              text[..<schemeEnd.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                  .range(of: #"^[A-Za-z][A-Za-z0-9+.\-]*$"#, options: .regularExpression) != nil else {
            return text
        }
        let afterScheme = text[schemeEnd.upperBound...]
        let authorityEnd = afterScheme.firstIndex { "/?#".contains($0) } ?? text.endIndex
        var authority = String(text[schemeEnd.upperBound..<authorityEnd])
        if let at = authority.lastIndex(of: "@"), let colon = authority[..<at].firstIndex(of: ":") {
            let password = String(authority[authority.index(after: colon)..<at])
            if !password.isEmpty, !isPlaceholder(password) {
                let occurrence = Occurrence(isHeader: false, name: "password", container: path, value: .string(password))
                if let substitute = replace(occurrence) {
                    authority.replaceSubrange(authority.index(after: colon)..<at, with: substitute)
                }
            }
        }

        let rest = text[authorityEnd...]
        var tail = String(rest)
        if let queryStart = rest.firstIndex(of: "?") {
            let queryEnd = rest[queryStart...].firstIndex(of: "#") ?? rest.endIndex
            let pieces = rest[rest.index(after: queryStart)..<queryEnd].split(separator: "&", omittingEmptySubsequences: false)
            let redactedPieces = pieces.map { piece -> String in
                guard let equals = piece.firstIndex(of: "=") else { return String(piece) }
                let rawName = String(piece[..<equals])
                let secret = String(piece[piece.index(after: equals)...])
                let name = rawName.removingPercentEncoding ?? rawName
                guard isSecretHeaderName(name), !secret.isEmpty, !isPlaceholder(secret) else { return String(piece) }
                let occurrence = Occurrence(isHeader: false, name: normalizedName(name), container: path, value: .string(secret))
                guard let substitute = replace(occurrence) else { return String(piece) }
                return rawName + "=" + substitute
            }
            tail = rest[..<queryStart] + "?" + redactedPieces.joined(separator: "&") + rest[queryEnd...]
        }
        return text[..<schemeEnd.upperBound] + authority + tail
    }
}
