import Foundation

/// One heading pattern for TXT chapter detection. Rules are data, so the user can edit the list.
///
/// `pattern` is an ICU regular expression (NSRegularExpression syntax) searched in ONE
/// normalized line: trimmed, with every whitespace run collapsed to a single U+0020.
/// Anchor it with `^` / `$` yourself. Only lines of at most `TXTBook.Options.maxTitleLength`
/// UTF-16 units are tried, and the first enabled rule that matches wins.
public struct ChapterRule: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// Volume / part level (卷, 部): level 0 when chapter headings also exist.
        case volume
        case chapter
    }

    public var id: String
    /// Label for the rule editor. Built-in rules carry an English label; localize by `id`.
    public var name: String
    public var pattern: String
    public var isEnabled: Bool
    public var kind: Kind

    public init(id: String, name: String, pattern: String, isEnabled: Bool = true, kind: Kind = .chapter) {
        self.id = id
        self.name = name
        self.pattern = pattern
        self.isEnabled = isEnabled
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey { case id, name, pattern, isEnabled, kind }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        pattern = try container.decode(String.self, forKey: .pattern)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .chapter
    }

    /// Whether `pattern` compiles. Rules that do not are ignored by the detector.
    public var isValid: Bool { (try? NSRegularExpression(pattern: pattern)) != nil }
}

extension ChapterRule {
    // Arabic (ASCII or full-width) or Chinese numerals, simplified and traditional.
    private static let digit = "[0-9０-９零〇一二两兩三四五六七八九十廿卅百千万萬壹贰貳叁參肆伍陆陸柒捌玖拾佰仟]"
    private static let number = "\(digit){1,9}"
    // Printed headings may space out each numeral, e.g. 第 一 百 零 二 回.
    private static let ordinal = "第 ?\(digit)(?: ?\(digit)){0,8} ?"
    // Everyday words that begin like a heading are not one: 第一集团军, 第一节课, 第三回合,
    // 第二话不说, 第十章回小说.
    private static let chapterUnit = "[章回节節集话話篇](?!团军|團軍|课|課|合|不说|不說|回小说|回小說)"
    // "【第一章】开始", "《第5章》".
    private static let open = "[【《\\[（(]?"
    private static let close = "[】》\\]）)]?"
    private static let separator = "[ :：、．.·—\\-]"
    // After the number: nothing, a separator and any title, or a short title glued on that has
    // no sentence punctuation ("第一章风起" is a heading; "第一章的内容很精彩，他想。" and a
    // long unpunctuated line that merely starts with 第一章 are prose).
    private static let title = "(?:\(separator).*|[^，。！？；,;!?…]{0,15})"
    // Special names stand alone or are followed by a separator.
    private static let separatedTitle = "(?:\(separator).*)?"

    private static let englishNumber: String = {
        let units = "one|two|three|four|five|six|seven|eight|nine"
        let teens = "ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen"
        let tens = "twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety"
        return "(?:\\d{1,5}|\(ChapterLabels.roman)|(?i:(?:\(tens))(?:[- ](?:\(units)))?|\(teens)|\(units)))"
    }()
    // Older novels also use "Chapter the First" (e.g. Wells, In the Days of the Comet).
    private static let englishOrdinal: String = {
        let units = "first|second|third|fourth|fifth|sixth|seventh|eighth|ninth"
        let teens = "tenth|eleventh|twelfth|thirteenth|fourteenth|fifteenth|sixteenth|seventeenth|eighteenth|nineteenth"
        let tens = "twent|thirt|fort|fift|sixt|sevent|eight|ninet"
        return "(?i:(?:the )?(?:\(units)|\(teens)|(?:\(tens))(?:ieth|y[- ](?:\(units)))))"
    }()
    // Nothing, or a title that is set off by punctuation or starts with a capital or a digit,
    // and does not end like a sentence ("Chapter 1 was hard." and "Part I knew was wrong"
    // are prose).
    private static let englishTitle = "(?:[.:]?|(?: *[.:：—–\\-]+ *| +(?![a-z])).*[^.,;])"

    /// The built-in rule list, in matching order.
    public static let defaults: [ChapterRule] = [
        ChapterRule(
            id: "zh.volume-and-chapter",
            name: "第X卷 … 第X章 (one line)",
            pattern: "^(?:正文 ?)?\(ordinal)[卷部][^，。！？；]{0,30}?\(ordinal)\(chapterUnit)\(title)$"
        ),
        ChapterRule(
            id: "zh.volume",
            name: "第X卷 / 第X部 / 卷X",
            pattern: "^(?:正文 ?)?(?:\(open)\(ordinal)[卷部]\(close)\(title)|卷\(number)\(separatedTitle))$",
            kind: .volume
        ),
        ChapterRule(
            id: "zh.chapter",
            name: "第X章 / 回 / 节 / 集 / 话 / 篇",
            pattern: "^(?:正文 ?)?\(open)\(ordinal)\(chapterUnit)\(close)\(title)$"
        ),
        ChapterRule(
            id: "zh.named",
            name: "序章 / 楔子 / 引子 / 前言 / 后记 / 尾声 / 终章 / 完结感言",
            pattern: "^(?:序章|序言|序幕|序|楔子|引子|引言|前言|后记|後記|后序|後序|尾声|尾聲|终章|終章|完本感言|完结感言|完結感言|附录|附錄)\(separatedTitle)$"
        ),
        ChapterRule(
            id: "zh.extra",
            name: "番外",
            // Alone, numbered, or set off by a separator; a short label may stand in front
            // ("免费番外1：…") when a number or separator follows.
            pattern: "^(?:番外篇?(?:\(number)\(title)|\(separatedTitle))|[^，。！？；,;!?…:： ]{1,6}番外篇?(?:\(number))?\(separator).*)$"
        ),
        ChapterRule(
            id: "en.volume",
            name: "Part N / Book N / Volume N",
            pattern: "^(?i:part|book|volume) \(englishNumber)\(englishTitle)$",
            kind: .volume
        ),
        ChapterRule(
            id: "en.chapter",
            name: "Chapter / Chap. / Ch. / Episode / Section N",
            pattern: "^(?:(?i:chapter) \(englishOrdinal)|(?:(?i:chapter|episode|section) |(?i:chap|ch)[.] ?)\(englishNumber))(?![.]\\d)\(englishTitle)$"
        ),
        ChapterRule(
            id: "en.named",
            name: "Prologue / Epilogue / Preface",
            pattern: "^(?i:prologue|epilogue|preface|foreword|introduction|afterword|interlude)\(englishTitle)$"
        ),
        ChapterRule(id: "multilingual.numbered", name: "Chapitre / Kapitel / Глава / 제N장 …", pattern: ChapterLabels.numbered),
        ChapterRule(id: "multilingual.framing", name: "Prólogo / Épilogue / Пролог …", pattern: ChapterLabels.framing),
    ]
}
