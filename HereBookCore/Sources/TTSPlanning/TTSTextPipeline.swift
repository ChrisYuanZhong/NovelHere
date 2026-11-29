import CoreModel
import Foundation

/// Hash of one sentence's TTS text: the first 16 bytes of SHA-256 over its UTF-8 bytes,
/// as 32 lowercase hex digits. Stored audio stays valid exactly as long as this is unchanged.
public struct SentenceHash: Hashable, Codable, Sendable, CustomStringConvertible {
    public let hex: String

    public init(ttsText: String) {
        hex = String(StableHash.sha256Hex(ttsText).prefix(32))
    }

    /// Nil unless `hex` is 32 lowercase hex digits.
    public init?(hex: String) {
        let isHex = hex.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
        guard hex.utf8.count == 32, isHex else { return nil }
        self.hex = hex
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let hash = SentenceHash(hex: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a sentence hash")
        }
        self = hash
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hex)
    }

    public var description: String { hex }
}

/// A user replacement (PLAN 6.10), e.g. for 多音字 and names.
public struct ReplacementRule: Codable, Sendable, Hashable, Identifiable {
    public enum Scope: String, Codable, Sendable, CaseIterable {
        /// "仅朗读": applied to TTS text only.
        case ttsOnly
        /// "显示 + 朗读": applied to the display text, before sentences are split.
        case displayAndTTS
    }

    public enum ValidationError: Error, Equatable, Sendable {
        case emptyPattern
        case invalidRegex
    }

    public var id: UUID
    /// Literal text (matched code point by code point, case-sensitive) or an ICU regular expression.
    public var pattern: String
    /// For a regex rule this is a template: `$1` inserts a capture group.
    public var replacement: String
    public var isRegex: Bool
    public var scope: Scope
    public var isEnabled: Bool
    /// Nil = every book.
    public var bookID: String?

    public init(
        id: UUID = UUID(),
        pattern: String,
        replacement: String,
        isRegex: Bool = false,
        scope: Scope = .ttsOnly,
        isEnabled: Bool = true,
        bookID: String? = nil
    ) {
        self.id = id
        self.pattern = pattern
        self.replacement = replacement
        self.isRegex = isRegex
        self.scope = scope
        self.isEnabled = isEnabled
        self.bookID = bookID
    }

    /// A rule that fails validation is ignored by the pipeline.
    public func validate() throws(ValidationError) {
        if pattern.isEmpty { throw .emptyPattern }
        if isRegex, (try? NSRegularExpression(pattern: pattern)) == nil { throw .invalidRegex }
    }
}

/// One sentence of a chapter together with what will be synthesized for it.
public struct TTSSentence: Hashable, Sendable {
    public let sentence: Sentence
    /// Empty when the sentence is skipped (needs no audio).
    public let ttsText: String
    /// Nil when the sentence is skipped.
    public let hash: SentenceHash?
    /// What the sentence counts against the request size: the number of characters of its
    /// TTS text unless given explicitly. 0 when skipped.
    public let characterCount: Int

    public init(sentence: Sentence, ttsText: String, characterCount: Int? = nil) {
        self.sentence = sentence
        self.ttsText = ttsText
        self.hash = ttsText.isEmpty ? nil : SentenceHash(ttsText: ttsText)
        self.characterCount = ttsText.isEmpty ? 0 : max(characterCount ?? ttsText.count, 1)
    }

    public var isSkipped: Bool { ttsText.isEmpty }
}

/// Display text -> TTS text, per sentence (PLAN 6.10). XML escaping happens later, in the provider.
public struct TTSTextPipeline: Sendable {
    /// Version of the built-in rules. They are frozen (see `BuiltInTTSRules`); the hash does
    /// not include this number, so it is for diagnostics only.
    public static let builtInRulesVersion = BuiltInTTSRules.version

    private let ttsRules: [CompiledRule]
    private let displayRules: [CompiledRule]

    /// Keeps the enabled, valid rules that are global or belong to `bookID`, in the given order.
    public init(rules: [ReplacementRule] = [], bookID: String? = nil) {
        let active = rules.filter { $0.isEnabled && ($0.bookID == nil || $0.bookID == bookID) }
        ttsRules = active.filter { $0.scope == .ttsOnly }.compactMap(CompiledRule.init)
        displayRules = active.filter { $0.scope == .displayAndTTS }.compactMap(CompiledRule.init)
    }

    /// The text to synthesize for one display sentence: built-in rules, then the "仅朗读" rules.
    /// Empty = skip the sentence.
    public func ttsText(for sentenceText: String) -> String {
        var text = BuiltInTTSRules.apply(sentenceText)
        guard !text.isEmpty, !ttsRules.isEmpty else { return text }
        for rule in ttsRules { text = rule.apply(to: text) }
        text = BuiltInTTSRules.collapseWhitespace(text)
        return BuiltInTTSRules.hasSpeakableContent(text) ? text : ""
    }

    /// Only the built-in rules.
    public static func builtInTTSText(for sentenceText: String) -> String {
        BuiltInTTSRules.apply(sentenceText)
    }

    public func hash(of ttsText: String) -> SentenceHash {
        SentenceHash(ttsText: ttsText)
    }

    /// Applies the "显示 + 朗读" rules. Run on the chapter's display text upstream (before it is
    /// split into sentences), never on text that positions already point into.
    public func displayText(for text: String) -> String {
        displayRules.reduce(text) { $1.apply(to: $0) }
    }

    /// TTS text and hash for every sentence of a chapter.
    public func prepare(_ sentences: [Sentence], in chapterText: String) -> [TTSSentence] {
        let units = Array(chapterText.utf16)
        return sentences.map { sentence in
            let range = sentence.range.clamped(to: 0..<units.count)
            let text = String(decoding: units[range], as: UTF16.self)
            return TTSSentence(sentence: sentence, ttsText: ttsText(for: text))
        }
    }
}

private enum CompiledRule: Sendable {
    case literal(pattern: String, replacement: String)
    case regex(NSRegularExpression, template: String)

    init?(_ rule: ReplacementRule) {
        guard !rule.pattern.isEmpty else { return nil }
        if rule.isRegex {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern) else { return nil }
            self = .regex(regex, template: rule.replacement)
        } else {
            self = .literal(pattern: rule.pattern, replacement: rule.replacement)
        }
    }

    func apply(to text: String) -> String {
        switch self {
        case .literal(let pattern, let replacement):
            return text.replacingOccurrences(of: pattern, with: replacement, options: .literal)
        case .regex(let regex, let template):
            let range = NSRange(text.startIndex..., in: text)
            return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
        }
    }
}
