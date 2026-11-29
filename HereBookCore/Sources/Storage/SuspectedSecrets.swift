import Foundation
import ListeningContracts
import TTSConfig

/// Storage's own look for secrets in a config that is about to be stored: a second search
/// behind `SecretRedaction`'s, which moves what it finds to the Keychain (secret-looking
/// names anywhere, URL passwords, key-shaped path segments and queries, the members and
/// pieces of body templates). This one also takes a key-shaped run anywhere in any string
/// and text the caller knows to be a secret, because a config of a shape v1 does not
/// understand (PLAN 5.2: saved all the same) may keep its key anywhere. The database is in
/// device backups (PLAN 11), so what is found here is not stored at all.
///
/// Used by `CloudConfigRepository`, which refuses a config in which anything is found, and
/// by `StoredCloudConfig.removingSuspectedSecrets`, which takes it out for good.
///
/// What is taken for a secret (the format has no schema, so this is a list, not a proof):
/// - text the caller knows to be one of the config's secrets, wherever it occurs;
/// - a string under a member with a secret-looking name (`SecretRedaction.isSecretHeaderName`),
///   at any depth below it and anywhere in the document, unless it is short enough to be a
///   switch ("1", "true") or is a web address, which is judged as text;
/// - in any string: a key-shaped run (the shape `DiagnosticLabel` refuses), the value of a
///   `name=value` pair whose name is secret-looking (a form body), and the value of a
///   `"name": "value"` member whose name is (a body template that is JSON but for its
///   placeholders);
/// - all of the above inside a string that is itself JSON (a body template).
///
/// Not found: a secret used as a member name, a JSON number, a string shorter than
/// `shortestSecret` under a secret-looking name, and a secret without a telling name or
/// shape (a short password in a URL path).
enum SuspectedSecrets {
    /// Stands where something was taken out. Unlike a placeholder of `SecretRedaction`
    /// nothing can be put back in its place: the value was not kept anywhere.
    static let marker = "{{HEREBOOK_REMOVED}}"

    /// A string shorter than this under a secret-looking name is a switch or a count
    /// (`"useCookies": "1"`), and a known secret shorter than this is not searched for (it
    /// would be found in ordinary words).
    static let shortestSecret = 6

    /// The config's own secrets as text to search for.
    static func texts(of secrets: ConfigSecrets) -> [String] {
        var found: [String] = []
        func collect(_ value: JSONValue) {
            switch value {
            case let .string(text): found.append(text)
            case let .array(items): items.forEach(collect)
            case let .object(members): members.values.forEach(collect)
            case .null, .bool, .int, .double: break
            }
        }
        if let primary = secrets.primary { found.append(primary) }
        secrets.others.forEach(collect)
        return found
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= shortestSecret && !isStandIn($0) }
    }

    /// `json` without anything taken for a secret. Equal to `json` when nothing was found.
    static func removed(from json: JSONValue, known: [String]) -> JSONValue {
        scrubbed(json, underSecretName: false, known: known, depth: 0)
    }

    /// The same for one string that is not part of the JSON (a config's name).
    static func removed(fromText text: String, known: [String]) -> String {
        scrubbed(text, known: known, depth: 0)
    }

    // MARK: - The document

    /// A string that is JSON is looked into; one inside that again is treated as text.
    private static let deepestNestedDocument = 2

    private static func scrubbed(_ value: JSONValue, underSecretName: Bool, known: [String], depth: Int) -> JSONValue {
        switch value {
        case let .object(members):
            var result: [String: JSONValue] = [:]
            for (name, member) in members {
                result[name] = scrubbed(
                    member, underSecretName: underSecretName || SecretRedaction.isSecretHeaderName(name),
                    known: known, depth: depth)
            }
            return .object(result)
        case let .array(items):
            return .array(items.map { scrubbed($0, underSecretName: underSecretName, known: known, depth: depth) })
        case let .string(text):
            if isStandIn(text) { return value }
            if underSecretName, isLongEnoughForASecret(text), !isWebAddress(text) { return .string(marker) }
            return .string(scrubbed(text, known: known, depth: depth))
        case .null, .bool, .int, .double:
            return value
        }
    }

    // MARK: - One string

    private static func scrubbed(_ text: String, known: [String], depth: Int) -> String {
        var result = text
        for secret in known {
            result = result.replacingOccurrences(of: secret, with: marker)
        }
        if depth < deepestNestedDocument, let document = nestedDocument(result) {
            // The string's own rules run on the strings inside, not on the JSON text.
            let clean = scrubbed(document, underSecretName: false, known: known, depth: depth + 1)
            return clean == document ? result : String(decoding: clean.serialized(), as: UTF8.self)
        }
        return withoutSecretPairs(withoutSecretMembers(withoutKeyShapedRuns(result)))
    }

    /// The JSON object or array that `text` is, if it is one.
    private static func nestedDocument(_ text: String) -> JSONValue? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, let last = trimmed.last,
              (first == "{" && last == "}") || (first == "[" && last == "]"),
              let document = try? JSONValue.parse(Data(trimmed.utf8)) else { return nil }
        return document
    }

    /// Replaces every stretch of letters, digits, `-` and `_` that holds a key-shaped run:
    /// `DiagnosticLabel.keyShapedRunLength` or more letters and digits in a row with a
    /// digit among them. The stretch goes as a whole, so no part of a key that is written
    /// with separators stays behind.
    private static func withoutKeyShapedRuns(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        var stretch = String.UnicodeScalarView()
        var run = 0
        var runHasDigit = false
        var stretchIsKeyShaped = false

        func isDigit(_ scalar: Unicode.Scalar) -> Bool { (0x30...0x39).contains(scalar.value) }
        func isLetter(_ scalar: Unicode.Scalar) -> Bool {
            (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
        }
        func endStretch() {
            if stretchIsKeyShaped {
                result.append(contentsOf: marker.unicodeScalars)
            } else {
                result.append(contentsOf: stretch)
            }
            stretch.removeAll()
            run = 0
            runHasDigit = false
            stretchIsKeyShaped = false
        }

        for scalar in text.unicodeScalars {
            if isDigit(scalar) || isLetter(scalar) {
                stretch.append(scalar)
                run += 1
                runHasDigit = runHasDigit || isDigit(scalar)
                if run >= DiagnosticLabel.keyShapedRunLength, runHasDigit { stretchIsKeyShaped = true }
            } else if scalar == "-" || scalar == "_" {
                stretch.append(scalar)
                run = 0
                runHasDigit = false
            } else {
                endStretch()
                result.append(scalar)
            }
        }
        endStretch()
        return String(result)
    }

    /// Replaces the value of every `name=value` piece (pieces are separated by `&`) whose
    /// name is secret-looking: `api_key=...&text=...`.
    private static func withoutSecretPairs(_ text: String) -> String {
        guard text.contains("=") else { return text }
        let pieces = text.split(separator: "&", omittingEmptySubsequences: false).map { piece -> String in
            guard let equals = piece.firstIndex(of: "=") else { return String(piece) }
            let value = piece[piece.index(after: equals)...]
            let name = String(piece[..<equals].reversed().prefix(while: isNameCharacter).reversed())
            guard !name.isEmpty, SecretRedaction.isSecretHeaderName(name), isLongEnoughForASecret(String(value)),
                  !value.contains(standInOpening) else { return String(piece) }
            return piece[...equals] + marker
        }
        return pieces.joined(separator: "&")
    }

    /// Replaces the string value of every `"name": "value"` whose name is secret-looking,
    /// in text that is not JSON as a whole: `{"api_key": "...", "speed": %d}`.
    private static func withoutSecretMembers(_ text: String) -> String {
        guard text.contains("\"") else { return text }
        let member = /"([^"\\]{1,64})"(\s*:\s*)"((?:[^"\\]|\\.)*)"/
        return text.replacing(member) { match in
            let value = String(match.3)
            guard SecretRedaction.isSecretHeaderName(String(match.1)), isLongEnoughForASecret(value),
                  !value.contains(standInOpening), !isWebAddress(value) else { return String(match.0) }
            return "\"\(match.1)\"\(match.2)\"\(marker)\""
        }
    }

    private static func isNameCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || "_-.[]".contains(character))
    }

    // MARK: - Tests on a value

    private static let standInOpening = "{{HEREBOOK_"

    /// A placeholder of `SecretRedaction` (the secret is in the Keychain) or the marker.
    private static func isStandIn(_ text: String) -> Bool {
        if text == marker || text == SecretRedaction.placeholder { return true }
        let numbered = "{{HEREBOOK_SECRET:"
        guard text.hasPrefix(numbered), text.hasSuffix("}}") else { return false }
        let digits = text.dropFirst(numbered.count).dropLast(2)
        return !digits.isEmpty && digits.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func isLongEnoughForASecret(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).count >= shortestSecret
    }

    /// An address is not a credential as a whole; its parts are judged by the string rules
    /// (and its password and query by `SecretRedaction` before).
    private static func isWebAddress(_ text: String) -> Bool {
        let lowered = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowered.hasPrefix("https://") || lowered.hasPrefix("http://")
    }
}
