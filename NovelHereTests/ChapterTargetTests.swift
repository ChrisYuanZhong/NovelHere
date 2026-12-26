import ListeningCoordinator
import ListeningShared
import Testing
@testable import NovelHere

/// Where PLAN 8's `GoToChapter` goes, and the chapter entity's id.
struct ChapterTargetTests {
    /// The test book's first files: a cover, front matter and a volume page before 第1章.
    private let titles = ["封面", "制作说明", "书籍简介", "第一卷 《黄雀》", "第1章 开场", "第2章 猫咪", "第3章 时间"]

    @Test func sectionIdentifierKeepsTheStoredOffset() throws {
        let place = try #require(ChapterEntity.place(of: "book/2@389"))
        #expect(place.index == 2)
        #expect(place.offset == 389)
        #expect(ChapterEntity.place(of: "book/2@-1") == nil)
    }

    @Test func aChapterEntityNamesItsBookAndIndex() throws {
        let target = try ChapterTarget(chapter: ("b", 3), number: 9, openBookID: "a", openBookTitles: titles)
        #expect(target?.bookID == "b")
        #expect(target?.index == 3)
    }

    /// "Chapter 1" is 第1章, the book's fifth file, not its cover.
    @Test func aNumberIsTheOneInTheChaptersTitle() throws {
        let first = try ChapterTarget(chapter: nil, number: 1, openBookID: "a", openBookTitles: titles)
        #expect(first?.bookID == "a")
        #expect(first?.index == 4)
        let third = try ChapterTarget(chapter: nil, number: 3, openBookID: "a", openBookTitles: titles)
        #expect(third?.index == 6)
    }

    @Test func aNumberNoChapterHasIsNotFound() {
        #expect(throws: IntentFailure.chapterNotFound) {
            try ChapterTarget(chapter: nil, number: 4, openBookID: "a", openBookTitles: titles)
        }
        #expect(throws: IntentFailure.chapterNotFound) {
            try ChapterTarget(chapter: nil, number: 1, openBookID: "a", openBookTitles: [])
        }
    }

    @Test func aNumberNeedsAnOpenBook() {
        #expect(throws: IntentFailure.playback(.noBookOpen)) {
            try ChapterTarget(chapter: nil, number: 1, openBookID: nil, openBookTitles: [])
        }
    }

    @Test func neitherAsksForAChapter() throws {
        #expect(try ChapterTarget(chapter: nil, number: nil, openBookID: "a", openBookTitles: titles) == nil)
    }

    @Test func idsRoundTrip() throws {
        let chapter = ChapterOutline(index: 41, title: "第四十二章", utf16Length: 10, textHash: "h", isFrontMatter: false)
        let entity = ChapterEntity(bookID: "6F1C-UUID", chapter: chapter)
        #expect(entity.id == "6F1C-UUID/41")
        let place = try #require(ChapterEntity.place(of: entity.id))
        #expect(place.bookID == "6F1C-UUID")
        #expect(place.index == 41)
        #expect(ChapterEntity.place(of: "no-slash") == nil)
        #expect(ChapterEntity.place(of: "/3") == nil)
        #expect(ChapterEntity.place(of: "a/-1") == nil)
        #expect(ChapterEntity.place(of: "a/x") == nil)
    }

    /// The entity carries the number its title gives, not its place in the book's files.
    @Test func aChapterEntityIsNumberedByItsTitle() {
        let chapter = ChapterOutline(index: 4, title: "第1章 开场", utf16Length: 10, textHash: "h", isFrontMatter: false)
        #expect(ChapterEntity(bookID: "a", chapter: chapter).number == 1)
        let volume = ChapterOutline(index: 3, title: "第一卷 《黄雀》", utf16Length: 10, textHash: "h", isFrontMatter: false)
        #expect(ChapterEntity(bookID: "a", chapter: volume).number == nil)
    }

    @Test func chaptersMatchByTitleOrTheNumberTheirTitleGives() {
        let chapter = ChapterOutline(index: 8, title: "第五章 天才", utf16Length: 10, textHash: "h", isFrontMatter: false)
        let entity = ChapterEntity(bookID: "a", chapter: chapter)
        #expect(entity.matches("天才"))
        #expect(entity.matches("5"))
        #expect(!entity.matches("9"))
        #expect(!entity.matches("序"))
        #expect(entity.matches("  "))
        let extra = ChapterOutline(index: 565, title: "免费番外1：差之分毫", utf16Length: 10, textHash: "h", isFrontMatter: false)
        #expect(ChapterEntity(bookID: "a", chapter: extra).matches("1"))
    }
}
