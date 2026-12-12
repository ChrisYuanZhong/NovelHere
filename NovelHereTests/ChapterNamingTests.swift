import Foundation
import Testing
@testable import NovelHere

/// How Siri and the Shortcuts app name and number a chapter (`ChapterNaming`): by the number
/// its title gives, never by its place among the book's files.
struct ChapterNamingTests {
    @Test(arguments: [
        ("第1章 开场", 1), ("第 5 章", 5), ("第十章 西装", 10), ("第十二章", 12), ("第二十一章", 21), ("第一百章", 100),
        ("第一百零三回", 103), ("第一千零一夜章", nil), ("第一千零一章", 1001), ("第两百章", 200), ("第一零三章", 103),
        ("第１２章", 12), ("【第七章】雨", 7), ("第一卷 第三章 雨", 3), ("第一话", 1), ("第三节", 3), ("第零章 序", 0),
        ("Chapter 12: Rain", 12), ("CHAPTER XII", 12), ("Part Two, chapter iv", 4), ("Chapter IIII", nil),
        ("12", 12), ("3. Rain", 3), ("3、雨", 3), ("1984", 1984),
        ("封面", nil), ("第一卷 《黄雀》", nil), ("免费番外1：差之分毫", nil), ("番外卷", nil), ("Prologue", nil),
        ("Chapters", nil), ("", nil),
    ] as [(String, Int?)])
    func theNumberATitleGives(title: String, number: Int?) {
        #expect(ChapterNaming.number(inTitle: title) == number)
    }

    /// The test book's 第1章 is its fifth file: the number comes from the title.
    @Test func aTitledChapterIsNumberedByItsTitle() {
        #expect(ChapterNaming(index: 4, title: "第1章 开场").number == 1)
        #expect(ChapterNaming(index: 0, title: "封面").number == nil)
    }

    /// As the shelf calls it: "Chapter N" by its place.
    @Test func aChapterWithoutATitleIsNumberedByItsPlace() {
        let untitled = ChapterNaming(index: 4, title: "  \n")
        #expect(untitled.title.isEmpty)
        #expect(untitled.number == 5)
        #expect(untitled.spoken(in: Locale(identifier: "en_US")) == "Chapter 5")
        // In the request's language, which may not be the app's.
        #expect(untitled.spoken(in: Locale(identifier: "zh-Hans")) == "第5章")
        #expect(ChapterNaming(index: 4, title: " 第1章 开场 ").spoken(in: Locale(identifier: "en_US")) == "第1章 开场")
    }

    @Test func aNumberNamesTheChapterWhoseTitleGivesIt() {
        let titles = ["封面", "制作说明", "书籍简介", "第一卷 《黄雀》", "第1章 开场", "第2章 猫咪", "第二卷", "第3章 时间"]
        #expect(ChapterNaming.index(ofNumber: 1, titles: titles) == 4)
        #expect(ChapterNaming.index(ofNumber: 3, titles: titles) == 7)
        #expect(ChapterNaming.index(ofNumber: 4, titles: titles) == nil)
        // The place of a titled chapter is not its number.
        #expect(ChapterNaming.index(ofNumber: 5, titles: titles) == nil)
    }

    /// Untitled parts (a TXT split by size) go by their place; a title that gives the number
    /// comes first.
    @Test func untitledChaptersGoByTheirPlace() {
        #expect(ChapterNaming.index(ofNumber: 2, titles: ["", "", ""]) == 1)
        #expect(ChapterNaming.index(ofNumber: 4, titles: ["", "", ""]) == nil)
        #expect(ChapterNaming.index(ofNumber: 1, titles: ["", "第1章"]) == 1)
    }
}
