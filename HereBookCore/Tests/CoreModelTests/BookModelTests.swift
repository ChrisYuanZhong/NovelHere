import Foundation
import Testing
import CoreModel

@Suite struct BookModelTests {
    @Test func textPositionOrdersByChapterThenOffset() {
        let positions = [
            TextPosition(chapterIndex: 2, utf16Offset: 0),
            TextPosition(chapterIndex: 1, utf16Offset: 50),
            TextPosition(chapterIndex: 1, utf16Offset: 7),
        ]
        #expect(positions.sorted() == [positions[2], positions[1], positions[0]])
        #expect(TextPosition(chapterIndex: 3) == TextPosition(chapterIndex: 3, utf16Offset: 0))
    }

    @Test func textPositionCodableUsesPlainFieldNames() throws {
        let data = try JSONEncoder().encode(TextPosition(chapterIndex: 4, utf16Offset: 120))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Int])
        #expect(object == ["chapterIndex": 4, "utf16Offset": 120])
        #expect(try JSONDecoder().decode(TextPosition.self, from: data) == TextPosition(chapterIndex: 4, utf16Offset: 120))
    }

    @Test func metadataAndTOCRoundTrip() throws {
        let metadata = BookMetadata(title: "天才俱乐部", author: "城城与蝉", language: "zh-CN", identifier: "urn:uuid:1", coverResource: "cover.webp")
        #expect(try JSONDecoder().decode(BookMetadata.self, from: JSONEncoder().encode(metadata)) == metadata)
        #expect(BookMetadata(title: "t").author == nil)

        let entry = TOCEntry(title: "第一章", level: 1, chapterIndex: 3, utf16Offset: 42)
        #expect(try JSONDecoder().decode(TOCEntry.self, from: JSONEncoder().encode(entry)) == entry)
        #expect(entry.position == TextPosition(chapterIndex: 3, utf16Offset: 42))
        let plain = TOCEntry(title: "序", chapterIndex: 0)
        #expect(plain.level == 0)
        #expect(plain.utf16Offset == 0)
    }

    @Test func chapterContentRoundTripsWithRunsAndAttachments() throws {
        let placeholder = String(ChapterContent.attachmentPlaceholder)
        #expect(placeholder.utf16.count == 1)
        #expect(placeholder.utf16.first == 0xFFFC)

        let chapter = ChapterContent(
            title: "第一章",
            text: "第一章\n\(placeholder)\n正文很重要",
            styleRuns: [
                .init(range: 0..<3, kind: .heading(level: 1)),
                .init(range: 8..<10, kind: .emphasis),
                .init(range: 8..<10, kind: .strong),
            ],
            attachments: [.init(utf16Offset: 4, resourceName: "images/a.webp", altText: "插图")],
            isFrontMatter: true
        )
        let decoded = try JSONDecoder().decode(ChapterContent.self, from: JSONEncoder().encode(chapter))
        #expect(decoded == chapter)
        #expect(Array(chapter.text.utf16)[chapter.attachments[0].utf16Offset] == 0xFFFC)

        let defaults = ChapterContent(title: "t", text: "x")
        #expect(defaults.styleRuns.isEmpty)
        #expect(defaults.attachments.isEmpty)
        #expect(!defaults.isFrontMatter)
        #expect(ChapterContent.StyleRun.Kind.heading(level: 1) != .heading(level: 2))
    }

    @Test func importErrorsCompareByCaseAndPayload() {
        #expect(BookImportError.malformed("a") == .malformed("a"))
        #expect(BookImportError.malformed("a") != .malformed("b"))
        #expect(BookImportError.drmProtected != .unsupportedFormat)
        #expect(BookImportError.chapterOutOfRange(3) != .chapterOutOfRange(4))
    }

    @Test func bookSourceCanBeUsedAsAnExistential() throws {
        struct OneChapter: BookSource {
            let metadata = BookMetadata(title: "t")
            let toc = [TOCEntry(title: "c", chapterIndex: 0)]
            let chapterCount = 1
            func chapter(at index: Int) throws -> ChapterContent {
                guard index == 0 else { throw BookImportError.chapterOutOfRange(index) }
                return ChapterContent(title: "c", text: "正文")
            }
            func resource(named name: String) throws -> Data {
                throw BookImportError.resourceNotFound(name)
            }
        }
        let source: any BookSource = OneChapter()
        #expect(try source.chapter(at: 0).text == "正文")
        #expect(throws: BookImportError.chapterOutOfRange(1)) { try source.chapter(at: 1) }
        #expect(throws: BookImportError.resourceNotFound("x")) { try source.resource(named: "x") }
    }
}
