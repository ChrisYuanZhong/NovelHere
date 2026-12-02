import Foundation

/// What a section's title says about the section, for books whose sections nest (FB2
/// sections, a Word document's heading levels): a section too long for one chapter is cut
/// into the subsections it holds when they are a part's chapters, and kept whole when they
/// are a chapter's scenes (decision 72, PLAN 4.9).
public enum SectionTitle {
    /// Whether a subsection titled `title` is one of the chapters of a section titled
    /// `parentTitle` rather than one of its scenes. Scenes are untitled, marked by signs alone
    /// ("* * *", "§"), or numbered inside a chapter: "1" or "II" under "Chapter 3", "Глава 3",
    /// "第三章" or "3". A number under any other title ("Part One", "Часть первая", none) is a
    /// chapter's, and so is every title with a word in it.
    public static func namesChapter(_ title: String, parentTitle: String) -> Bool {
        namesChapter(title, underChapter: isChapter(parentTitle))
    }

    /// `namesChapter(_:parentTitle:)` with the parent's `isChapter` already known, for
    /// callers that ask about many subsections of one section.
    public static func namesChapter(_ title: String, underChapter: Bool) -> Bool {
        guard title.unicodeScalars.contains(where: isWordScalar) else { return false }
        return !(underChapter && isNumber(title))
    }

    /// A chapter's own title: a number alone, a chapter word first ("Chapter 5", "Chapter
    /// Five: The Storm", "Ch. 5", "Глава пятая", "Kapitel 5"), or 第…章 ("第五章 归乡").
    public static func isChapter(_ title: String) -> Bool {
        let line = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return false }
        return isNumber(line)
            || line.range(of: chapterWord, options: [.regularExpression, .caseInsensitive]) != nil
            || line.range(of: chineseChapter, options: .regularExpression) != nil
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
        // Roman numerals, in one case: "IV", "iv" (not "Iv", nor a word such as "DID").
        let upper = core.uppercased()
        guard core == upper || core == core.lowercased() else { return false }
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
}
