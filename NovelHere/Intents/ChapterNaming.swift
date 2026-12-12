import Foundation

/// How Siri and the Shortcuts app call a chapter (PLAN 8 `GetReadingStatus`, `GetStatus`,
/// `GoToChapter`): by its title, as the reader's contents and the shelf do, and by the number
/// that title gives it ("第3章 时间" is chapter 3). Never by its place among the book's files:
/// that counts the cover, front matter and volume pages, so the test book's 第1章 is its
/// fifth file and "chapter 5" would name the wrong one. A chapter without a title is
/// "Chapter N" by its place, as the shelf calls it.
nonisolated struct ChapterNaming: Equatable {
    /// 0-based, as the library counts.
    let index: Int
    /// Trimmed; empty for a chapter without one.
    let title: String

    init(index: Int, title: String) {
        self.index = index
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The number people call the chapter by: the one its title gives, or its place when it
    /// has no title; nil for a title that numbers no chapter (封面, 第一卷 《黄雀》, 番外).
    var number: Int? {
        title.isEmpty ? index + 1 : Self.number(inTitle: title)
    }

    /// What Siri says for the chapter: its title, or "Chapter N" in the request's language.
    /// Plain text, which survives the trip to Siri (`StatusSummary.sentence`).
    func spoken(in locale: Locale) -> String {
        guard title.isEmpty else { return title }
        var name = LocalizedStringResource("Chapter \(index + 1)")
        name.locale = locale
        return String(localized: name)
    }

    /// The chapter `number` names in a book with these chapter titles (`GoToChapter`'s
    /// number): the first whose title gives that number, else the untitled chapter at that
    /// place; nil when there is none.
    static func index(ofNumber number: Int, titles: [String]) -> Int? {
        let chapters = titles.enumerated().map { ChapterNaming(index: $0.offset, title: $0.element) }
        if let titled = chapters.first(where: { !$0.title.isEmpty && $0.number == number }) {
            return titled.index
        }
        let place = number - 1
        return chapters.indices.contains(place) && chapters[place].title.isEmpty ? place : nil
    }

    // MARK: - The number in a title

    /// "第3章 时间", "【第一百零三回】", "第 5 章" (the unit 章 / 回 / 节 / 话 / 集 / 篇, as the TXT
    /// chapter rules have them); "Chapter 12: Rain", "CHAPTER XII"; a title that is a number
    /// or starts with one and a separator ("12", "3. Rain", "3、雨"). Nil otherwise: 第一卷
    /// is a volume, not a chapter.
    static func number(inTitle title: String) -> Int? {
        if let match = title.firstMatch(of: /第\s*([0-9０-９零〇一二两三四五六七八九十百千]{1,9})\s*[章回节话集篇]/) {
            return value(ofNumeral: match.1)
        }
        if let match = title.firstMatch(of: /(?i)\bchapter\s+([0-9]{1,9}|[ivxlcdm]{1,15})\b/) {
            return Int(match.1) ?? romanValue(match.1)
        }
        if let match = title.firstMatch(of: /^([0-9０-９]{1,9})(?:$|[\s.、:：)）])/) {
            return value(ofNumeral: match.1)
        }
        return nil
    }

    /// Arabic digits (ASCII or full width), or a Chinese numeral below 10,000: 十二 is 12,
    /// 一百零三 is 103, and digits without a unit read in place (一零三 is 103).
    private static func value(ofNumeral numeral: Substring) -> Int? {
        let arabic = numeral.compactMap(arabicDigit)
        if arabic.count == numeral.count {
            return arabic.reduce(0) { $0 * 10 + $1 }
        }
        var total = 0
        var digit = 0
        var inPlace = 0
        var hasUnit = false
        for character in numeral {
            if let value = chineseDigits[character] {
                digit = value
                inPlace = inPlace * 10 + value
            } else if let unit = chineseUnits[character] {
                // 十二: a unit with no digit before it counts once.
                total += (digit == 0 ? 1 : digit) * unit
                digit = 0
                hasUnit = true
            } else {
                return nil
            }
        }
        return hasUnit ? total + digit : inPlace
    }

    private static func arabicDigit(_ character: Character) -> Int? {
        guard ("0"..."9").contains(character) || ("０"..."９").contains(character) else { return nil }
        return character.wholeNumberValue
    }

    private static let chineseDigits: [Character: Int] = [
        "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
    ]

    private static let chineseUnits: [Character: Int] = ["十": 10, "百": 100, "千": 1000]

    /// A Roman numeral written the usual way (XII, xiv); nil for letters that are not one.
    private static func romanValue(_ numeral: Substring) -> Int? {
        let values: [Character: Int] = ["I": 1, "V": 5, "X": 10, "L": 50, "C": 100, "D": 500, "M": 1000]
        let letters = numeral.uppercased().compactMap { values[$0] }
        guard letters.count == numeral.count, !letters.isEmpty else { return nil }
        var total = 0
        for (offset, value) in letters.enumerated() {
            let next = offset + 1 < letters.count ? letters[offset + 1] : 0
            total += value < next ? -value : value
        }
        return roman(total) == numeral.uppercased() ? total : nil
    }

    /// `total` in Roman numerals, to check that a parsed numeral was written the usual way.
    private static func roman(_ total: Int) -> String {
        let steps = [
            (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"), (50, "L"), (40, "XL"),
            (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I"),
        ]
        var rest = total
        var text = ""
        for (value, letters) in steps {
            while rest >= value {
                text += letters
                rest -= value
            }
        }
        return text
    }
}
