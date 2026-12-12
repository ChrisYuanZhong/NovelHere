import Foundation

/// What a section's title says about the section, for books whose sections nest (FB2
/// sections, a Word document's heading levels): a section too long for one chapter is cut
/// into the subsections it holds when they are a part's chapters, and kept whole when they
/// are a chapter's scenes (decision 72, PLAN 4.9).
public enum SectionTitle {
    /// A section titled as a chapter by its number alone ("I", "3", "3. The Storm") that is
    /// longer than this (UTF-16 units of text, about) is taken for a part numbered as its
    /// chapters are (`isChapter(_:length:)`): three times TXT's longest chapter.
    public static let numberedPartLength = 60_000

    /// Whether a subsection titled `title` is one of the chapters of a section titled
    /// `parentTitle` rather than one of its scenes. Scenes are untitled, marked by signs alone
    /// ("* * *", "§"), or numbered inside a chapter: "1" or "II" under "Chapter 3", "Глава 3",
    /// "第三章", "3", "3. The Storm" or "Prologue". A number under any other title ("Part
    /// One", "Часть первая", none) is a chapter's, and so is every title with a word in it.
    public static func namesChapter(_ title: String, parentTitle: String) -> Bool {
        namesChapter(title, underChapter: isChapter(parentTitle))
    }

    /// `namesChapter(_:parentTitle:)` with the parent's `isChapter` already known, for
    /// callers that ask about many subsections of one section.
    public static func namesChapter(_ title: String, underChapter: Bool) -> Bool {
        guard title.unicodeScalars.contains(where: isWordScalar) else { return false }
        return !(underChapter && isNumber(title))
    }

    /// A chapter's own title: a number alone, a number before a name ("3. The Storm", "III.
    /// The Calm", "1 The Pier", "一、归乡"), a chapter word first ("Chapter 5", "Chapter Five:
    /// The Storm", "Ch. 5", "Глава пятая", "Kapitel 5"), 第…章 ("第五章 归乡"), or a prologue or
    /// an epilogue ("Prologue", "Пролог", "楔子").
    public static func isChapter(_ title: String) -> Bool {
        kind(of: title) != nil
    }

    /// Whether a section titled `title` and `length` long (UTF-16 units of text, about) is a
    /// chapter, so that the subsections it numbers are its scenes: `isChapter(_:)`, except
    /// that a section titled so by its number alone ("I", "3", "3. The Storm") and longer
    /// than `numberedPartLength` is a part numbered as its chapters are ("I" holding "1" to
    /// "4", "1" holding "1.1" to "1.9"): chapters run that long far more rarely than parts.
    public static func isChapter(_ title: String, length: Int) -> Bool {
        switch kind(of: title) {
        case .named: true
        case .numbered: length <= numberedPartLength
        case nil: false
        }
    }

    /// A number alone, with signs around it: "1", "12.", "3.1", "IV", "iv", "Ⅳ", "十二",
    /// "— 3 —", "[5]".
    public static func isNumber(_ title: String) -> Bool {
        var scalars = title.unicodeScalars[...]
        while let first = scalars.first, !isWordScalar(first) { scalars.removeFirst() }
        while let last = scalars.last, !isWordScalar(last) { scalars.removeLast() }
        guard !scalars.isEmpty, scalars.count <= 12 else { return false }
        let core = String(scalars)
        if core.range(of: "^\\p{Nd}+(?:[.\\-]\\p{Nd}+)*$", options: .regularExpression) != nil { return true }
        if scalars.allSatisfy({ (0x2160...0x2188).contains($0.value) }) { return true }
        if scalars.allSatisfy({ chineseNumerals.contains($0) }) { return true }
        return isRomanNumeral(core)
    }

    // MARK: Kinds of chapter title

    private enum Kind {
        /// By a word: "Chapter 5", 第五章, "Prologue".
        case named
        /// By its number alone: "5", "V", "5. The Storm".
        case numbered
    }

    private static func kind(of title: String) -> Kind? {
        let line = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        if line.range(of: chapterWord, options: [.regularExpression, .caseInsensitive]) != nil
            || line.range(of: chineseChapter, options: .regularExpression) != nil
            || line.range(of: framingWord, options: [.regularExpression, .caseInsensitive]) != nil
            || line.range(of: chineseFraming, options: .regularExpression) != nil {
            return .named
        }
        return isNumber(line) || isNumberedName(line) ? .numbered : nil
    }

    /// A number, a separator and a name: "3. The Storm", "12: Night", "1 The Pier", "III. The
    /// Calm", "IV — The Calm", "一、归乡". Roman and Chinese numerals need a sign after them,
    /// so "I knew", "X-Men" and 一个人 are not numbered.
    private static func isNumberedName(_ line: String) -> Bool {
        if line.range(of: arabicNumberedName, options: .regularExpression) != nil { return true }
        if line.range(of: chineseNumberedName, options: .regularExpression) != nil { return true }
        guard let match = line.range(of: romanNumberedName, options: .regularExpression) else { return false }
        let numeral = line[match].prefix { !$0.isWhitespace && !".:)—–-".contains($0) }
        return numeral.unicodeScalars.allSatisfy { (0x2160...0x2188).contains($0.value) } || isRomanNumeral(String(numeral))
    }

    /// Roman numerals, in one case: "IV", "iv" (not "Iv", nor a word such as "DID").
    private static func isRomanNumeral(_ text: String) -> Bool {
        let upper = text.uppercased()
        guard !text.isEmpty, text == upper || text == text.lowercased() else { return false }
        return upper.range(of: romanNumeral, options: .regularExpression) != nil
    }

    // MARK: Patterns

    /// A letter or a number: what a title needs to name anything.
    private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    private static let chineseNumerals = Set("零〇一二两兩三四五六七八九十廿卅百千万萬壹贰貳叁參肆伍陆陸柒捌玖拾佰仟".unicodeScalars)

    private static let romanNumeral = "^(?=[MDCLXVI])M{0,4}(?:CM|CD|D?C{0,3})(?:XC|XL|L?X{0,3})(?:IX|IV|V?I{0,3})$"

    /// "Chapter" in the languages FB2 and Word books are most often written in, as the
    /// title's first word.
    private static let chapterWord = "^(?:chapter|chap|ch|глава|розділ|раздел|kapitel|kapittel|chapitre"
        + "|cap[ií]tulo|capitolo|rozdzia[lł]|kapitola|hoofdstuk|luku)(?![\\p{L}\\p{N}])"

    /// 第…章 and its kin (回, 节, 話), as TXT's chapter rule has them.
    private static let chineseChapter = "^第 ?[0-9０-９零〇一二两兩三四五六七八九十廿卅百千万萬]{1,9} ?[章回节節话話]"

    /// A prologue or an epilogue, in the same languages, as the title's first word.
    private static let framingWord = "^(?:prologue|[ée]pilogue|prolog|epilog|pr[oó]logo|ep[ií]logo"
        + "|proloog|epiloog|prologi|epilogi|пролог|эпилог|епілог)(?![\\p{L}\\p{N}])"

    /// 序章, 楔子 and 尾声, as TXT's named rule has them.
    private static let chineseFraming = "^(?:序章|序幕|楔子|尾声|尾聲|终章|終章)"

    /// Arabic digits ("3", "3.1", "１２"), then a sign or a space, then a letter.
    private static let arabicNumberedName = "^\\p{Nd}+(?:[.\\-]\\p{Nd}+)*(?:\\s*[.:)、．：—–\\-]\\s*|\\s+)\\p{L}"

    /// Chinese numerals, then 、 or another sign (or a space), then a letter.
    private static let chineseNumberedName = "^[零〇一二两兩三四五六七八九十廿卅百千万萬壹贰貳叁參肆伍陆陸柒捌玖拾佰仟]+"
        + "(?:\\s*[、.．:：]\\s*|\\s+)\\p{L}"

    /// Roman numerals (checked by `isRomanNumeral`), then a sign: a period, a colon, a
    /// parenthesis or a dash (a hyphen only after a space), then a letter.
    private static let romanNumberedName = "^(?:[IVXLCDM]+|[ivxlcdm]+|[\\x{2160}-\\x{2188}]+)"
        + "(?:\\s*[.:)—–]|\\s+-)\\s*\\p{L}"
}
