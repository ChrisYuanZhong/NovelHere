import Foundation
import Testing
@testable import TXTImport

/// What section titles say: a part's chapters, a chapter's scenes (PLAN 4.9).
@Suite struct SectionTitleTests {
    @Test(arguments: ["1", "12.", "3.1", "IV", "iv", "xii", "Ⅳ", "十二", "— 3 —", "[5]", "(7)", "１２"])
    func numbersAlone(_ title: String) {
        #expect(SectionTitle.isNumber(title))
        #expect(SectionTitle.isChapter(title))
    }

    @Test(arguments: ["", "* * *", "One", "Iv", "DID", "MIXED", "Chapter 1", "1 The Pier", "I knew", "Part II"])
    func notNumbers(_ title: String) {
        #expect(!SectionTitle.isNumber(title))
    }

    @Test(arguments: [
        "Chapter 5", "CHAPTER FIVE: The Storm", "Ch. 5", "chapter", "Глава 5", "ГЛАВА ПЕРВАЯ", "Розділ 2", "Kapitel 3",
        "Chapitre 4", "Capítulo 6", "第五章 归乡", "第 12 回", "7",
    ])
    func chapterTitles(_ title: String) {
        #expect(SectionTitle.isChapter(title))
    }

    @Test(arguments: ["", "Part One", "Часть первая", "Book II", "The Storm", "Chapters of My Life", "Chase", "第一卷 山路", "Epilogue"])
    func otherTitles(_ title: String) {
        #expect(!SectionTitle.isChapter(title))
    }

    @Test func chaptersAndScenes() {
        // Words name chapters wherever they are.
        #expect(SectionTitle.namesChapter("The Pier", parentTitle: "Part One"))
        #expect(SectionTitle.namesChapter("Evening", parentTitle: "Chapter 3"))
        #expect(SectionTitle.namesChapter("Chapter 1", parentTitle: ""))
        // A number names a part's chapter, not a chapter's scene.
        #expect(SectionTitle.namesChapter("I", parentTitle: "Часть первая"))
        #expect(SectionTitle.namesChapter("1", parentTitle: ""))
        #expect(SectionTitle.namesChapter("1", parentTitle: "The Storm"))
        #expect(!SectionTitle.namesChapter("1", parentTitle: "Chapter 3"))
        #expect(!SectionTitle.namesChapter("II", parentTitle: "Глава 3"))
        #expect(!SectionTitle.namesChapter("2", parentTitle: "第三章"))
        #expect(!SectionTitle.namesChapter("2", parentTitle: "12"))
        // Untitled and marked sections are scenes.
        #expect(!SectionTitle.namesChapter("", parentTitle: "Part One"))
        #expect(!SectionTitle.namesChapter("* * *", parentTitle: "Part One"))
        #expect(!SectionTitle.namesChapter("§", parentTitle: ""))
        #expect(SectionTitle.namesChapter("1", underChapter: false))
        #expect(!SectionTitle.namesChapter("1", underChapter: true))
    }
}
