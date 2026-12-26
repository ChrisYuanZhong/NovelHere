import Foundation

/// Detect a printed list in reflowed text. These are also the only data available
/// when changing an existing import from bookmarks to automatic navigation.
/// See ICDAR 2013, "Table of Contents Recognition and Extraction for Heterogeneous
/// Book Documents", §III. A title is evidence only when followed by a list.
struct PrintedContents {
    private(set) var rows = IndexSet()
    private(set) var titles: [Int: String] = [:]

    // Conventional book captions (see also the Babel locale 'contents' field).
    // Normalize only for comparison. The actual heading retains the original script.
    private static let captions = Set([
        "目录", "目錄", "目次", "もくじ", "차례", "목차", "สารบัญ", "Mục lục",
        "Daftar isi", "Kandungan", "Talaan ng nilalaman", "မာတိကာ",
        "Contents", "Table of contents", "Contents at a glance", "Table des matières", "Sommaire",
        "Inhaltsverzeichnis", "Inhalt", "Inhoud", "Inhoudsopgave", "Índice", "Índice general",
        "Contenido", "Tabla de contenido", "Tabla de contenidos", "Sumário", "Sommario",
        "Índex", "Contingut", "Cuprins", "Innehåll", "Innehållsförteckning", "Indhold",
        "Indholdsfortegnelse", "Innhold", "Innholdsfortegnelse", "Sisällys", "Sisällysluettelo",
        "Efnisyfirlit", "Spis treści", "Obsah", "Tartalom", "Tartalomjegyzék", "Kazalo",
        "Sadržaj", "Садржај", "Содержание", "Оглавление", "Зміст", "Съдържание",
        "Περιεχόμενα", "Πίνακας περιεχομένων", "İçindekiler", "Turinys", "Saturs", "Sisukord",
        "المحتويات", "جدول المحتويات", "الفهرس", "فهرس المحتويات", "فهرست", "فهرست مطالب",
        "תוכן העניינים", "תוכן עניינים", "विषय सूची", "अनुक्रमणिका", "সূচিপত্র", "பொருளடக்கம்"
    ].map(key))

    private static func key(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased()
            .filter { !$0.isWhitespace && !":：".contains($0) && $0.unicodeScalars.first?.properties.generalCategory != .format }
            .replacingOccurrences(of: "i\u{307}", with: "i")
    }

    static func isCaption(_ text: String) -> Bool {
        text.utf16.count <= 64 && captions.contains(key(text))
    }

    struct Reference {
        let title: String
        let index: Int
        let page: Int
        let leader: Bool
        let numbered: Bool
    }

    // Handle decimal digits from any script, OCR-glued numbers, and Roman front
    // matter. Never count a bare chapter number (e.g. "Chapter 12") as a page.
    static func reference(_ text: String, at index: Int) -> Reference? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        guard let last = line.last else { return nil }
        guard last.isWholeNumber || "ivxlcdIVXLCD".contains(last) || line.first?.isWholeNumber == true else { return nil }
        let leader = ["..", "…", "⋯", "··", "••", "——", "--", "ــ", "．．"].contains { line.contains($0) }
        let value: Int
        let prefix: Substring
        if last.isWholeNumber {
            let digits = line.reversed().prefix { $0.isWholeNumber }
            guard digits.count <= 6 else { return nil }
            prefix = line.dropLast(digits.count)
            value = digits.reversed().reduce(0) { $0 * 10 + ($1.wholeNumberValue ?? 0) }
        } else if leader, line.first?.isWholeNumber == true {
            // Some RTL extractions place the page number before the leader.
            let digits = line.prefix { $0.isWholeNumber }
            guard digits.count <= 6 else { return nil }
            prefix = line.dropFirst(digits.count)
            value = digits.reduce(0) { $0 * 10 + ($1.wholeNumberValue ?? 0) }
        } else {
            let roman = line.reversed().prefix { "ivxlcdIVXLCD".contains($0) }
            guard !roman.isEmpty, roman.count <= 8 else { return nil }
            prefix = line.dropLast(roman.count)
            guard leader || prefix.last?.isWhitespace == true else { return nil }
            guard let number = PageNumberPattern.romanValue(line.suffix(roman.count)) else { return nil }
            value = number
        }
        guard value > 0, prefix.contains(where: \.isLetter) else { return nil }
        let numbered = prefix.contains(where: \.isNumber)
        if !numbered && !leader && HeadingChapters.standard.kind(of: line) != nil {
            let label = prefix.trimmingCharacters(in: .whitespaces)
            guard label.last?.isPunctuation == true || HeadingChapters.standard.kind(of: label) != nil else { return nil }
        }
        let title = prefix.trimmingCharacters(in: CharacterSet(charactersIn: ".．…⋯•·—-ـ：: ").union(.whitespaces))
        return Reference(title: title, index: index, page: value, leader: leader, numbered: numbered)
    }

    init(_ paragraphs: [PDFParagraph]) {
        if paragraphs.contains(where: { $0.printedLink != nil }) {
            for (i, paragraph) in paragraphs.enumerated() {
                if case .contents(let title) = paragraph.printedLink {
                    rows.insert(i)
                    titles[i] = title
                }
            }
            return
        }
        detect(count: paragraphs.count) { paragraphs[$0].text }
    }

    init(rows input: [PrintedLinks.Row]) {
        detect(count: input.count) { input[$0].text }
        // A damaged leader or stray punctuation can break a long directory
        // into several islands. Use consecutive reference-dense pages as a
        // second signal. Never extend through a page of ordinary prose.
        guard input.first?.page != nil else { return }
        var start = 0
        var active: Int?
        while start < input.count {
            var end = start + 1
            while end < input.count, input[end].page == input[start].page { end += 1 }
            let range = start..<end
            defer { start = end }
            let refs = range.filter { i in
                input[i].text.utf16.count <= 100 && Self.reference(input[i].text, at: i) != nil
            }
            guard refs.count >= 3, refs.count * 4 >= range.count, let last = refs.last else {
                active = nil
                continue
            }
            if active == nil {
                active = range.first { titles[$0] != nil || Self.isCaption(input[$0].text) }
            }
            guard let first = active, first <= last else { continue }
            if titles[first] == nil { titles[first] = input[first].text }
            for i in range where i > first && i <= last { titles[i] = nil }
            rows.insert(integersIn: first...last)
        }
    }

    private mutating func detect(count: Int, text: (Int) -> String) {
        var marker: Int?
        var references: [Reference] = []
        func finish() {
            defer { references.removeAll(keepingCapacity: true); marker = nil }
            guard let first = references.first, let last = references.last else { return }
            let start = marker ?? first.index
            let continuation = rows.last.map { previous in
                if start - previous <= 2 { return true }
                guard start - previous <= 16 else { return false }
                return (previous + 1..<start).allSatisfy { i in
                    let line = text(i)
                    return !line.contains("。") && line.utf16.count <= 100
                        && HeadingChapters.standard.kind(of: line) == nil
                }
            } ?? false
            guard references.count >= (marker == nil && !continuation ? 3 : 2),
                  references.count * 4 >= last.index - first.index + 1 else { return }
            let leaders = references.filter(\.leader).count
            let numbered = references.filter(\.numbered).count
            // Allow repeated page numbers, OCR outliers and a restart after preliminary pages.
            let ordered = zip(references, references.dropFirst()).filter { $0.page <= $1.page }.count
            guard leaders >= 2 || (ordered * 2 >= references.count - 1 &&
                (marker != nil || continuation || numbered >= 3)) else { return }
            if !continuation {
                titles[start] = marker.map(text) ?? String(localized: "Contents")
            }
            let lower = continuation ? (rows.last ?? start) : start
            rows.insert(integersIn: lower...last.index)
        }
        for i in 0..<count {
            let raw = text(i)
            guard raw.utf16.count <= 100 else { finish(); continue }
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let last = line.last else { continue }
            if Self.isCaption(line) {
                finish()
                marker = i
            } else if "。！？!?；;.।؟".contains(last) {
                finish()
            } else if let reference = Self.reference(line, at: i) {
                if let previous = references.last, i - previous.index > 16 { finish() }
                references.append(reference)
            }
        }
        finish()
    }
}
