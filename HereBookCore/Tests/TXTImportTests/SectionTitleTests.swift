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

    @Test(arguments: [
        "", "Part One", "Часть первая", "Book II", "The Storm", "Chapters of My Life", "Chase", "第一卷 山路",
        "I knew", "X-Men", "Mix: Tape", "一个人", "3rd Watch", "Prologues and Their Uses", "* * *",
    ])
    func otherTitles(_ title: String) {
        #expect(!SectionTitle.isChapter(title))
        #expect(!SectionTitle.isChapter(title, length: 1_000))
    }

    @Test(arguments: [
        "3. The Storm", "12: Night", "1 The Pier", "3.1 Methods", "III. The Calm", "iv. the calm", "IV — The Calm",
        "IV—The Calm", "Ⅲ. The Calm", "一、归乡", "十二 归乡", "１２．夜",
    ])
    func numbersBeforeNames(_ title: String) {
        #expect(SectionTitle.isChapter(title))
        #expect(!SectionTitle.isNumber(title))
        // Its numbered sections are scenes.
        #expect(!SectionTitle.namesChapter("1", parentTitle: title))
    }

    @Test(arguments: ["Prologue", "Epilogue: Years Later", "Пролог", "ЭПИЛОГ", "Épilogue", "Prólogo", "Prolog", "楔子", "尾声"])
    func prologuesAndEpilogues(_ title: String) {
        #expect(SectionTitle.isChapter(title))
        #expect(SectionTitle.isChapter(title, length: 1_000_000))
        #expect(!SectionTitle.namesChapter("2", parentTitle: title))
    }

    @Test func titlesNumberedAloneAreChaptersUpToAPartsLength() {
        let limit = SectionTitle.numberedPartLength
        for title in ["I", "3", "3. The Storm", "III. The Calm"] {
            #expect(SectionTitle.isChapter(title, length: limit))
            #expect(!SectionTitle.isChapter(title, length: limit + 1))
        }
        // A chapter word says so whatever the length.
        for title in ["Chapter 3", "Глава 3", "第三章", "Prologue"] {
            #expect(SectionTitle.isChapter(title, length: limit * 10))
        }
        #expect(!SectionTitle.isChapter("Part One", length: 0))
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
