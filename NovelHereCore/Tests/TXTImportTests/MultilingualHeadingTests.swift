import Testing
@testable import TXTImport

@Suite struct MultilingualHeadingTests {
    @Test func numberedLabelsAndRegionalForms() {
        let titles = [
            "Chapter the First", "CHAPTER TWENTY-THIRD", "Chapter Fortieth", "Ch.9", "Ch. 8", "Chap. IV", "Episode Twenty-One", "Section 4: Winter", "Prolog",
            "CHAPITRE IX. La mer", "Capítulo 1 — El viaje", "Capitolo 4", "Capítol 6",
            "Kapitel 3", "Kapittel 2", "Hoofdstuk 15", "Luku 1", "Peatükk 1", "Nodaļa 2",
            "Skyrius 3", "Rozdział IV", "Kapitola 8", "Глава 12. Дом", "Розділ 2",
            "Поглавље 3", "Poglavlje 2", "Poglavje 2", "Κεφάλαιο 1", "Bölüm 2",
            "3. fejezet", "2. Bölüm", "פרק 3", "الفصل ٣", "فصل ۲", "अध्याय ३", "অধ্যায় ১",
            "பாடம் 1", "Chương 1: Mùa xuân", "Bab II", "บทที่๓", "제 1 장", "12화",
            "第３話", "第十二章", "Пролог", "Épilogue", "Epílogo", "プロローグ", "에필로그"
        ]
        let text = titles.map { $0 + "\nBody text.\n" }.joined()
        #expect(TXTBook.previewTOC(text: text, rules: ChapterRule.defaults).map(\.title) == titles)
    }

    @Test func proseAndBareNumbersAreNotTitles() {
        let prose = ["Chapitre 3 est difficile.", "Capítulo 2 termina aquí.", "Kapitel CIVIL",
                     "Section 2.4", "Section CIVIL", "Chapitre 2.3", "Section 2 applies to everyone.", "Episode three was short.", "12", "IV",
                     "Le chapitre 4", "Глава 5 была короткой.", "Bab II selesai.", "제3장에서는"]
        for line in prose {
            let toc = TXTBook.previewTOC(text: "Start.\n\(line)\nEnd.", rules: ChapterRule.defaults)
            #expect(toc.allSatisfy { $0.title.isEmpty }, "\(line)")
        }
    }
}
