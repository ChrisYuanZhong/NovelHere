import EPUBImport
import Foundation

/// List labels from `numbering.xml`, kept modest: a bullet list item gets "•", a numbered one
/// its number in the level's text ("%1." -> "3."), counted per list from the level's start.
/// Restarts, overrides and legal numbering are not followed; formats other than the common
/// Latin and Chinese counting ones are written as decimal numbers.
struct DOCXNumbering: Sendable {
    struct Level: Sendable {
        var start = 1
        var format = "decimal"
        var text: String?
        /// The level's own indentation (`w:lvl/w:pPr/w:ind`): a list's hanging indent.
        var indentation: ParagraphProperties?
    }

    /// The most levels a list has (ECMA-376: 0...8).
    static let levelCount = 9
    /// The most lists kept.
    static let maxLists = 10_000
    /// The longest level text kept. Word's are a few characters ("%1.", "(%2)"); a longer one
    /// would be copied into every item, so the level is numbered as plain decimals instead.
    static let maxLevelTextLength = 64

    /// Abstract list id -> its levels.
    private var abstractLists: [String: [Int: Level]] = [:]
    /// List instance id (`w:numId`) -> abstract list id.
    private var lists: [String: String] = [:]
    /// The counts so far, per list instance and level.
    private var counters: [String: [Int: Int]] = [:]

    init(root: LXNode?) {
        guard let root else { return }
        for abstract in root.children(named: "abstractnum").prefix(Self.maxLists) {
            guard let id = abstract.wordAttribute("abstractNumId") else { continue }
            var levels: [Int: Level] = [:]
            for element in abstract.children(named: "lvl") {
                guard let index = DOCXMarkup.integer(element.wordAttribute("ilvl")),
                      (0..<Self.levelCount).contains(index), levels[index] == nil else { continue }
                var level = Level()
                if let start = DOCXMarkup.integer(element.childValue("start")), (0...100_000).contains(start) {
                    level.start = start
                }
                level.format = element.childValue("numfmt")?.lowercased() ?? "decimal"
                if let text = element.childValue("lvltext"), text.utf16.count <= Self.maxLevelTextLength {
                    level.text = text
                }
                if let indent = element.child(named: "ppr")?.child(named: "ind") {
                    level.indentation = ParagraphProperties(indentation: indent)
                }
                levels[index] = level
            }
            if abstractLists[id] == nil { abstractLists[id] = levels }
        }
        for list in root.children(named: "num").prefix(Self.maxLists) {
            guard let id = list.wordAttribute("numId"), let abstract = list.childValue("abstractnumid") else { continue }
            if lists[id] == nil { lists[id] = abstract }
        }
    }

    /// The indentation list `id` gives its items at `level`; nil when it gives none.
    func indentation(list id: String, level: Int) -> ParagraphProperties? {
        guard id != "0", let abstract = lists[id] else { return nil }
        return abstractLists[abstract]?[level]?.indentation
    }

    /// The label of the next item of list `id` at `level`, with the space after it; nil for
    /// no list (`numId` 0 removes a style's numbering) or a level without a label.
    mutating func nextLabel(list id: String, level: Int) -> String? {
        guard id != "0", let abstract = lists[id], let levels = abstractLists[abstract],
              (0..<Self.levelCount).contains(level), let current = levels[level] else { return nil }
        var counts = counters[id] ?? [:]
        counts[level] = (counts[level] ?? current.start - 1) + 1
        // A new item ends the deeper lists under the previous one.
        for deeper in (level + 1)..<Self.levelCount { counts[deeper] = nil }
        counters[id] = counts

        switch current.format {
        case "bullet":
            return "• "
        case "none":
            return nil
        default:
            guard let text = current.text else { return Self.format(counts[level] ?? current.start, current.format) + ". " }
            var label = text
            for index in (0...level).reversed() {
                let number = counts[index] ?? levels[index]?.start ?? 1
                label = label.replacingOccurrences(
                    of: "%\(index + 1)", with: Self.format(number, levels[index]?.format ?? "decimal"))
            }
            label = label.trimmingCharacters(in: .whitespaces)
            return label.isEmpty ? nil : label + " "
        }
    }

    static func format(_ number: Int, _ format: String) -> String {
        switch format {
        case "decimalzero":
            return number < 10 && number >= 0 ? "0\(number)" : "\(number)"
        case "lowerroman":
            return roman(number)?.lowercased() ?? "\(number)"
        case "upperroman":
            return roman(number) ?? "\(number)"
        case "lowerletter":
            return letters(number)?.lowercased() ?? "\(number)"
        case "upperletter":
            return letters(number) ?? "\(number)"
        case "chinesecounting", "chinesecountingthousand", "ideographtraditional", "japanesecounting",
             "taiwanesecounting", "taiwanesecountingthousand":
            return chinese(number) ?? "\(number)"
        default:
            return "\(number)"
        }
    }

    private static func roman(_ number: Int) -> String? {
        guard (1...3999).contains(number) else { return nil }
        let values = [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"), (50, "L"), (40, "XL"),
                      (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")]
        var rest = number
        var result = ""
        for (value, symbol) in values {
            while rest >= value {
                result += symbol
                rest -= value
            }
        }
        return result
    }

    /// A, B, ... Z, AA, BB, ... as Word counts letters.
    private static func letters(_ number: Int) -> String? {
        guard (1...780).contains(number) else { return nil }
        let letter = Character(UnicodeScalar(UInt8(65 + (number - 1) % 26)))
        return String(repeating: letter, count: (number - 1) / 26 + 1)
    }

    /// 一 ... 九十九.
    private static func chinese(_ number: Int) -> String? {
        guard (1...99).contains(number) else { return nil }
        let digits = Array("〇一二三四五六七八九")
        let tens = number / 10, ones = number % 10
        var result = ""
        if tens > 1 { result.append(digits[tens]) }
        if tens > 0 { result.append("十") }
        if ones > 0 || tens == 0 { result.append(digits[ones]) }
        return result
    }
}
