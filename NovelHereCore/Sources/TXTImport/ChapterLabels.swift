import Foundation

/// Numbered headings in unstructured text, including scanned pages. Reference for
/// labels and number placement: https://cdn.docbook.org/release/xsl/current/common/
/// (each locale's "chapter" title template). These are literal words, not regexes.
/// Append a spelling to the appropriate group to support another label.
enum ChapterLabels {
    static let beforeNumber = [
        "Chapitre", "Capítulo", "Capitulo", "Capítol", "Capitolo", "Capitolul", "Cap.",
        "Kapitel", "Kapittel", "Hoofdstuk", "Luku", "Peatükk", "Skyrius", "Nodaļa",
        "Rozdział", "Rozdzial", "Kapitola", "Poglavlje", "Poglavje", "Поглавље",
        "Глава", "Розділ", "Κεφάλαιο", "Bölüm", "Atala",
        "פרק", "فصل", "الفصل", "अध्याय", "অধ্যায়", "অধ্যায়", "பாடம்",
        "Chương", "Bab"
    ]
    static let afterNumber = ["fejezet", "Bölüm", "Kapitel", "Kapitola", "Luku"]
    static let standalone = [
        "Prolog", "Epilog", "Prólogo", "Epílogo", "Épilogue",
        "Prologo", "Epilogo", "Proloog", "Epiloog", "Prologi", "Epilogi",
        "Пролог", "Эпилог", "Епілог", "プロローグ", "エピローグ", "프롤로그", "에필로그"
    ]

    private static func words(_ labels: [String]) -> String {
        "(?i:" + labels.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")"
    }

    // A number alone is too ambiguous. Require a label and a boundary before
    // any title. Roman numerals must be well formed ("civil" isn't a number).
    static let roman = #"(?=[MDCLXVI])M{0,3}(?:CM|CD|D?C{0,3})(?:XC|XL|L?X{0,3})(?:IX|IV|V?I{0,3})"#
    private static let number = #"(?:\p{Nd}{1,5}|(?i:\#(roman)))"#
    private static let title = #"(?:[.:：]?| ?[.:：—–-] ?\S.*| [\p{Lu}\p{Lt}\p{Lo}“«「『][^.!?。！？؟।]*)"#
    static let numbered = "^(?:" + [
        words(beforeNumber) + " " + number,
        number + "[.]? " + words(afterNumber),
        #"บทที่ ?\p{Nd}{1,5}"#,
        #"(?:제 ?)?\p{Nd}{1,5} ?[장화]"#,
    ].joined(separator: "|") + #")(?![.]\d)"# + title + "$"
    static let framing = "^" + words(standalone) + #"(?: ?[:：—–-] ?\S.*)?$"#
}
