import Foundation
import TXTImport

/// TXTImport's chapter-heading rules (`ChapterRule`), applied to the paragraphs of a document
/// that marks no chapters of its own, as the TXT importer applies them to lines: a paragraph
/// of at most `maxTitleLength` UTF-16 units is a heading when an enabled rule matches it, the
/// first such rule deciding its kind.
struct HeadingRules {
    /// TXT's longest heading line (`TXTBook.Options.maxTitleLength`).
    static let defaultMaxTitleLength = 60

    let maxTitleLength: Int
    private let matchers: [(expression: NSRegularExpression, kind: ChapterRule.Kind)]
    /// All patterns as one alternation: most short paragraphs are dialog, and one search rules
    /// them out (as in TXTImport).
    private let prefilter: NSRegularExpression?

    init(rules: [ChapterRule] = ChapterRule.defaults, maxTitleLength: Int = HeadingRules.defaultMaxTitleLength) {
        self.maxTitleLength = maxTitleLength
        let matchers = rules.compactMap { rule -> (NSRegularExpression, ChapterRule.Kind)? in
            guard rule.isEnabled, let expression = try? NSRegularExpression(pattern: rule.pattern) else { return nil }
            return (expression, rule.kind)
        }
        self.matchers = matchers
        let patterns = matchers.map(\.0.pattern)
        // Joining would renumber capture groups, so patterns with back-references are tried one by one.
        let hasBackReference = patterns.contains { $0.range(of: #"\\[1-9k]"#, options: .regularExpression) != nil }
        prefilter = patterns.count > 1 && !hasBackReference
            ? try? NSRegularExpression(pattern: patterns.map { "(?:\($0))" }.joined(separator: "|"))
            : nil
    }

    /// The kind of heading a normalized paragraph is; nil when it is none.
    func kind(of paragraph: String) -> ChapterRule.Kind? {
        let length = paragraph.utf16.count
        guard !matchers.isEmpty, length > 0, length <= maxTitleLength else { return nil }
        let range = NSRange(location: 0, length: length)
        if let prefilter, prefilter.firstMatch(in: paragraph, range: range) == nil { return nil }
        return matchers.first { $0.expression.firstMatch(in: paragraph, range: range) != nil }?.kind
    }
}
