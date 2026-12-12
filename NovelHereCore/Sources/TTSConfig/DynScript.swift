import Foundation

/// Recognizes the one "@dyn:" script shape NovelHere understands; it is not an interpreter.
///
/// The shape is a text sanitizer: define a regex-replacement rule that matches XML-special
/// characters only, apply it to the text to be spoken, and optionally wrap the result with a
/// one-slot format string:
///
///     @dyn:
///     <rules> = def:<rule definition>;
///     <text> = keyword.jxd_executeRegexRules:<rules>;
///     [<name> =] format('...%@...', <text>);      (optional)
///
/// NovelHere does not run the rule. It XML-escapes the text instead, which is what such a rule
/// is there to approximate.
enum DynScript {
    struct Sanitizer: Equatable {
        /// The format string of the optional wrapping call, with exactly one `%@`.
        var wrapperFormat: String?
    }

    static let prefix = "@dyn:"

    static func isScript(_ text: String) -> Bool {
        text.trimmed.hasPrefix(prefix)
    }

    /// True when what the rule matches is made of XML-special characters (or their entity
    /// names) only, so escaping stands in for it. A rule that matches ordinary text is a
    /// pronunciation or clean-up rule; dropping it would change what is spoken.
    ///
    /// A definition reads `<pattern> @=><replacement>`. With several `@=>` the grammar is not
    /// known, so every part must then pass the test.
    static func touchesOnlyXMLSpecials(_ rule: String) -> Bool {
        let parts = rule.components(separatedBy: "@=>")
        guard parts.count >= 2 else { return false }
        let patterns = parts.count == 2 ? [parts[0]] : parts
        return patterns.enumerated().allSatisfy { index, part in
            var rest = part
            for entity in ["&amp;", "&lt;", "&gt;", "&quot;", "&apos;"] {
                rest = rest.replacingOccurrences(of: entity, with: "&")
            }
            let specials = Set("&<>\"'")
            let regexSyntax = Set("|\\[]()")
            guard rest.allSatisfy({ specials.contains($0) || regexSyntax.contains($0) || $0.isWhitespace }) else {
                return false
            }
            // The last of several parts may be an empty replacement.
            return rest.contains(where: specials.contains) || (index > 0 && index == parts.count - 1)
        }
    }

    static func recognize(_ script: String) -> Sanitizer? {
        let identifier = #"[A-Za-z_][A-Za-z0-9_]*"#
        let pattern = #"^\s*@dyn:\s*"#
            + "(\(identifier))" + #"\s*=\s*def:(.*?);\s*"#
            + "(\(identifier))" + #"\s*=\s*keyword\.jxd_executeRegexRules:\s*\1\s*"#
            + #"(?:;\s*(?:"# + identifier + #"\s*=\s*)?format\(\s*(?:'([^']*)'|"([^"]*)")\s*,\s*\3\s*\)\s*)?"#
            + #";?\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return nil
        }
        let whole = NSRange(script.startIndex..., in: script)
        guard let match = regex.firstMatch(in: script, range: whole) else { return nil }
        func group(_ index: Int) -> String? {
            Range(match.range(at: index), in: script).map { String(script[$0]) }
        }
        // A rule definition must not itself contain another statement of the script.
        guard let rule = group(2), !rule.contains("jxd_executeRegexRules"), touchesOnlyXMLSpecials(rule) else {
            return nil
        }
        guard let format = group(4) ?? group(5) else { return Sanitizer(wrapperFormat: nil) }
        guard format.components(separatedBy: "%@").count == 2 else { return nil }
        return Sanitizer(wrapperFormat: format)
    }
}
