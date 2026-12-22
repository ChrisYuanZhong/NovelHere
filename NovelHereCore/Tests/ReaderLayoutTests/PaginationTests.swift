import CoreGraphics
import CoreModel
import CoreText
import Foundation
import Testing
@testable import ReaderLayout

/// Pagination (PLAN 4.5 "paginate with CTFramesetter + CTFrameGetVisibleStringRange off the
/// main thread; cache page ranges; re-anchor by character offset"): pages cover the chapter,
/// each fits, the anchor's page comes first, re-anchoring keeps the character, paginations
/// are kept per layout.
@Suite struct PaginationTests {
    static let longChapter = Fixture.chapter(repeats: 6)

    /// Pages in order, each beginning where the one before ends, from 0 to the end.
    static func expectCovers(_ pagination: Pagination, _ text: ChapterText, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(pagination.isComplete, sourceLocation: sourceLocation)
        #expect(pagination.chapterLength == text.length, sourceLocation: sourceLocation)
        #expect(pagination.pages.first?.range.lowerBound == 0, sourceLocation: sourceLocation)
        #expect(pagination.pages.last?.range.upperBound == text.length, sourceLocation: sourceLocation)
        for (page, next) in zip(pagination.pages, pagination.pages.dropFirst()) {
            #expect(page.range.upperBound == next.range.lowerBound, sourceLocation: sourceLocation)
        }
        #expect(pagination.pages.allSatisfy { !$0.range.isEmpty }, sourceLocation: sourceLocation)
    }

    @Test(arguments: [0, 0.5, 1.0])
    func pagesCoverTheChapterWithoutGapOrOverlap(anchorShare: Double) async {
        let engine = PageLayoutEngine()
        let text = Fixture.text(Self.longChapter)
        for spec in [Fixture.phone, Fixture.phoneLandscape] {
            let anchor = Int(Double(text.length - 1) * anchorShare)
            let pagination = await engine.pagination(of: text, in: spec, around: anchor)
            Self.expectCovers(pagination, text)
            #expect(pagination.pages.count > 10)
        }
    }

    /// Every page fits its column whole: laid out from the whole chapter's string as the
    /// paginator does, and as `PageFrame` lays it out alone.
    @Test(arguments: [0, 0.6])
    func everyPageFits(anchorShare: Double) async {
        let engine = PageLayoutEngine()
        let text = Fixture.text(Self.longChapter)
        let anchor = Int(Double(text.length) * anchorShare)
        let pagination = await engine.pagination(of: text, in: Fixture.phone, around: anchor)
        for page in pagination.pages {
            let frame = chapterFrame(text, page: page, spec: Fixture.phone)
            #expect(CTFrameGetVisibleStringRange(frame).length == page.range.count, "page \(page.range)")
            #expect(PageFrame(text: text, page: page, spec: Fixture.phone).visibleRange == page.range)
        }
    }

    /// Pages are full: from each page's start, the column holds no more than up to the next
    /// page's start (laid out forward) or the page plus one more line would not fit (laid
    /// out backward). Only the chapter's first page may be short.
    @Test func pagesBeforeTheAnchorAreFullToo() async {
        let engine = PageLayoutEngine()
        let text = Fixture.text(Self.longChapter)
        let pagination = await engine.pagination(of: text, in: Fixture.phone, around: text.length * 3 / 4)
        let column = Fixture.phone.textRect.size
        let lineHeight = CTFontGetAscent(text.style.body) + CTFontGetDescent(text.style.body)
        for page in pagination.pages.dropFirst().dropLast() {
            let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
            let used = frame.lines.last!.rect.maxY - frame.lines.first!.rect.minY
            #expect(column.height - used < lineHeight + text.style.lineSpacing + text.style.paragraphSpacing + 1,
                    "page \(page.range) uses \(used) of \(column.height)")
        }
    }

    @Test func theAnchorsPageComesFirstAndBeginsAtItsLine() async throws {
        let engine = PageLayoutEngine()
        let text = Fixture.text(Self.longChapter)
        // A character on the third line of a paragraph past the middle.
        let lines = PageFrame(text: text, page: Page(range: 0..<text.length), spec: Fixture.phone).lines
        let starts = Set(text.paragraphs.starts)
        let third = try #require(lines.indices.first { index in
            index >= lines.count / 2 && !starts.contains(lines[index].range.lowerBound)
                && !starts.contains(lines[index - 1].range.lowerBound)
        })
        let anchor = lines[third].range.lowerBound + 3
        let snapshots = await engine.snapshots(of: text, in: Fixture.phone, around: anchor)
        let first = try #require(snapshots.first)
        #expect(first.pages.count == 1)
        let page = try #require(first.pages.first)
        #expect(page.range.contains(anchor))
        let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
        #expect(frame.lines.first?.range.contains(anchor) == true)
        // Then its neighbors on both sides.
        let second = try #require(snapshots.dropFirst().first)
        #expect(second.pages.count == 3)
        #expect(second.pages[1] == page)
        // Each snapshot holds the one before it, and the last is complete.
        for (earlier, later) in zip(snapshots, snapshots.dropFirst()) {
            let start = try #require(later.pages.firstIndex(of: earlier.pages[0]))
            #expect(Array(later.pages[start..<(start + earlier.pages.count)]) == earlier.pages)
        }
        Self.expectCovers(try #require(snapshots.last), text)
        #expect(snapshots.count <= 3 + snapshots.last!.pages.count / PaginationJob.reportInterval)
    }

    /// Five changes of text size in a row, each re-anchored on the first character of the
    /// page shown before: every new page holds that character, and the character the reader
    /// started from is still on the page at the end. Kept as the anchor instead, it is on the
    /// first line of every page.
    @Test func reanchoringAfterFiveSizeChangesKeepsTheCharacter() async throws {
        let engine = PageLayoutEngine()
        let content = Self.longChapter
        let start = await engine.pagination(of: Fixture.text(content), in: Fixture.phone)
        let original = start.pages[10].range.lowerBound + 5
        var shownFirst = try #require(start.pageIndex(containing: original).map { start.pages[$0].range.lowerBound })
        for size in [23.0, 15, 31, 12, 26] {
            let text = Fixture.text(content, size: size)
            let pagination = await engine.pagination(of: text, in: Fixture.phone, around: shownFirst)
            let index = try #require(pagination.pageIndex(containing: shownFirst))
            #expect(pagination.pages[index].range.contains(shownFirst), "size \(size)")
            shownFirst = pagination.pages[index].range.lowerBound
        }
        let final = await engine.pagination(of: Fixture.text(content, size: 26), in: Fixture.phone, around: shownFirst)
        let finalPage = final.pages[try #require(final.pageIndex(containing: shownFirst))]
        #expect(finalPage.range.contains(original))

        for size in [22.0, 17, 35, 13, 28] {
            let text = Fixture.text(content, size: size)
            let pagination = await engine.pagination(of: text, in: Fixture.phoneLandscape, around: original)
            let page = pagination.pages[try #require(pagination.pageIndex(containing: original))]
            let frame = PageFrame(text: text, page: page, spec: Fixture.phoneLandscape)
            #expect(frame.lines.first?.range.contains(original) == true, "size \(size)")
        }
    }

    @Test func turningThePageReanchors() async throws {
        let engine = PageLayoutEngine()
        let text = Fixture.text(Self.longChapter)
        let portrait = await engine.pagination(of: text, in: Fixture.phone)
        let anchor = portrait.pages[7].range.lowerBound
        let landscape = await engine.pagination(of: text, in: Fixture.phoneLandscape, around: anchor)
        let index = try #require(landscape.pageIndex(containing: anchor))
        #expect(landscape.pages[index].range.lowerBound <= anchor)
        #expect(landscape.pages != portrait.pages)
        Self.expectCovers(landscape, text)
    }

    @Test func aKeptPaginationIsServedAtOnceWhateverItsAnchor() async throws {
        let engine = PageLayoutEngine()
        let text = Fixture.text(Self.longChapter)
        let laidOut = await engine.pagination(of: text, in: Fixture.phone, around: 400)
        let served = await engine.snapshots(of: text, in: Fixture.phone, around: text.length - 10)
        #expect(served == [laidOut])
        // A theme changes no page.
        let dark = Fixture.text(Self.longChapter, appearance: ReaderAppearance(themes: ReaderThemes(both: .dark)))
        #expect(await engine.snapshots(of: dark, in: Fixture.phone, around: 0) == [laidOut])
        #expect(await engine.cachedLayout(of: dark, in: Fixture.phone) == laidOut)
        #expect(await engine.layoutsStarted == 1)
        // Anything that moves a character is another layout.
        _ = await engine.pagination(of: text, in: Fixture.phoneLandscape)
        _ = await engine.pagination(of: Fixture.text(Self.longChapter, size: 20), in: Fixture.phone)
        var inset = Fixture.phone
        inset.insets.top += 1
        #expect(await engine.cachedLayout(of: text, in: inset) == nil)
        _ = await engine.pagination(of: text, in: inset)
        #expect(await engine.layoutsStarted == 4)
    }

    /// Decision 121, review R3: a text the reader showed before (a text replacement turned
    /// off and on again) has pages kept from then, cut around the place of then. Asked for
    /// afresh, it is cut around the place of now, whose line begins its page, and that is
    /// what is kept from then on.
    @Test func aPaginationAskedForAfreshIsCutAroundItsAnchorAndReplacesTheKeptOne() async throws {
        let engine = PageLayoutEngine()
        let text = Fixture.text(Self.longChapter)
        let kept = await engine.pagination(of: text, in: Fixture.phone)
        // A line in the middle of one of the kept pages: the reader's place now.
        let page = kept.pages[kept.pages.count / 2]
        let lines = PageFrame(text: text, page: page, spec: Fixture.phone).lines
        let anchor = lines[lines.count / 2].range.lowerBound
        #expect(anchor > page.range.lowerBound)
        // Not afresh, the kept pages come back, and the place is in the middle of its page.
        #expect(await engine.snapshots(of: text, in: Fixture.phone, around: anchor) == [kept])

        var snapshots: [Pagination] = []
        for await pagination in await engine.layout(text, in: Fixture.phone, around: anchor, afresh: true) {
            snapshots.append(pagination)
        }
        let afresh = try #require(snapshots.last)
        #expect(await engine.layoutsStarted == 2)
        Self.expectCovers(afresh, text)
        let index = try #require(afresh.pageIndex(containing: anchor))
        #expect(afresh.pages[index].range.lowerBound == anchor)
        #expect(afresh.pages != kept.pages)
        // The new pages are the kept ones now.
        #expect(await engine.cachedLayout(of: text, in: Fixture.phone) == afresh)
        #expect(await engine.snapshots(of: text, in: Fixture.phone, around: 0) == [afresh])
        #expect(await engine.layoutsStarted == 2)
    }

    /// Decision 121: a chapter read again is laid out like the one on screen when the same
    /// characters are set alike, whatever the colors; another text, size or run is not.
    @Test func textsLayOutAlikeWhenNothingMovesACharacter() throws {
        let text = Fixture.text(Self.longChapter)
        #expect(text.laysOutLike(Fixture.text(Self.longChapter)))
        #expect(text.laysOutLike(Fixture.text(Self.longChapter, appearance: ReaderAppearance(themes: ReaderThemes(both: .dark)))))
        var replaced = Self.longChapter
        replaced.text = replaced.text.replacingOccurrences(of: "我", with: "吾")
        #expect(replaced.text != Self.longChapter.text)
        #expect(!text.laysOutLike(Fixture.text(replaced)))
        #expect(!text.laysOutLike(Fixture.text(Self.longChapter, size: 20)))
        var restyled = Self.longChapter
        restyled.styleRuns.append(.init(range: try #require(Self.secondParagraph), kind: .heading(level: 1)))
        #expect(!text.laysOutLike(Fixture.text(restyled)))
    }

    /// The launch's restyle (decision 70) gives a chapter new runs under the same text; the
    /// reader that reads it again gets pages laid out with them, not the ones kept for the
    /// old runs.
    @Test func aChapterRestyledUnderTheSameTextIsLaidOutAgain() async throws {
        let engine = PageLayoutEngine()
        let old = Fixture.text(Self.longChapter)
        let oldPages = await engine.pagination(of: old, in: Fixture.phone)
        var content = Self.longChapter
        let second = try #require(Self.secondParagraph)
        content.styleRuns.append(.init(range: second, kind: .heading(level: 1)))
        let restyled = Fixture.text(content)
        #expect(restyled.text == old.text)

        #expect(await engine.cachedLayout(of: restyled, in: Fixture.phone) == nil)
        let restyledPages = await engine.pagination(of: restyled, in: Fixture.phone)
        #expect(await engine.layoutsStarted == 2)
        #expect(restyledPages.pages != oldPages.pages)
        #expect(await PageLayoutEngine().pagination(of: restyled, in: Fixture.phone) == restyledPages)
    }

    /// The UTF-16 range of `longChapter`'s second paragraph (the first after its heading).
    static var secondParagraph: Range<Int>? {
        let paragraphs = longChapter.text.components(separatedBy: "\n")
        guard paragraphs.count > 2 else { return nil }
        let start = paragraphs[0].utf16.count + 1
        return start..<start + paragraphs[1].utf16.count
    }

    @Test func theLeastRecentlyUsedPaginationIsDropped() async {
        let engine = PageLayoutEngine(cacheLimit: 2)
        let texts = [19.0, 20, 21].map { Fixture.text(size: $0) }
        for text in texts { _ = await engine.pagination(of: text, in: Fixture.phone) }
        #expect(await engine.cachedLayout(of: texts[0], in: Fixture.phone) == nil)
        #expect(await engine.cachedLayout(of: texts[1], in: Fixture.phone) != nil)
        // Used just now: the 21 pt one is dropped next.
        _ = await engine.pagination(of: texts[0], in: Fixture.phone)
        #expect(await engine.cachedLayout(of: texts[2], in: Fixture.phone) == nil)
        #expect(await engine.cachedLayout(of: texts[1], in: Fixture.phone) != nil)
        #expect(await engine.layoutsStarted == 4)
    }

    /// A canceled pagination stops and has no result, so the engine keeps nothing of it.
    @Test func aCanceledPaginationStops() async {
        let text = Fixture.text(Self.longChapter)
        let reports = await Task { () -> (result: Pagination?, reports: Int) in
            let job = PaginationJob(text: text, spec: Fixture.phone)
            var reports = 0
            let result = job.run(anchor: 0) { _ in
                reports += 1
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return (result, reports)
        }.value
        #expect(reports.result == nil)
        #expect(reports.reports == 1)
    }

    /// A layout canceled before it began, or while its framesetter was set up, reports nothing.
    @Test func aLayoutCanceledFirstReportsNothing() async {
        let text = Fixture.text(Self.longChapter)
        let reports = await Task { () -> Int in
            withUnsafeCurrentTask { $0?.cancel() }
            var reports = 0
            _ = PaginationJob.layOut(text, in: Fixture.phone, around: 0) { _ in reports += 1 }
            _ = ColumnLayoutJob.layOut(text, in: Fixture.phone, around: 0) { _ in reports += 1 }
            return reports
        }.value
        #expect(reports == 0)
    }

    /// A wide picture that shares its paragraph with text (here with the first-line indent)
    /// is sized for its line, so it stays inside the column.
    @Test func aWidePictureInAnIndentedParagraphStaysInTheColumn() async throws {
        let content = ChapterContent(
            title: "T", text: "\u{FFFC}A caption that shares the picture's paragraph.\n" + Fixture.passages[0],
            attachments: [.init(utf16Offset: 0, resourceName: "wide.png")])
        let text = Fixture.text(content, appearance: ReaderAppearance(indentsFirstLine: true), images: ["wide.png": Fixture.image(width: 2000, height: 400)])
        let page = try #require(await PageLayoutEngine().pagination(of: text, in: Fixture.phone).pages.first)
        let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
        let rect = try #require(frame.pictures.first?.rect)
        let column = Fixture.phone.textRect
        #expect(rect.minX > column.minX)
        #expect(rect.maxX <= column.maxX + 0.5, "picture ends at \(rect.maxX), the column at \(column.maxX)")
    }

    @Test func aTallPictureGetsAPageOfItsOwn() async throws {
        let before = Fixture.passages[0...3].joined(separator: "\n")
        let after = Fixture.passages[4...6].joined(separator: "\n")
        let content = ChapterContent(
            title: "T", text: before + "\n\u{FFFC}\n" + after,
            attachments: [.init(utf16Offset: before.utf16.count + 1, resourceName: "tall.png")])
        let picture = Fixture.image(width: 1200, height: 3000)
        let text = Fixture.text(content, images: ["tall.png": picture])
        let engine = PageLayoutEngine()
        let pagination = await engine.pagination(of: text, in: Fixture.phone, around: text.length - 1)
        Self.expectCovers(pagination, text)
        let imageStart = before.utf16.count + 1
        let index = try #require(pagination.pages.firstIndex { $0.isImagePage })
        let page = pagination.pages[index]
        #expect(page.range == imageStart..<(imageStart + 2))
        #expect(pagination.pages[index - 1].range.upperBound == imageStart)
        #expect(pagination.pages.filter(\.isImagePage).count == 1)

        // Scaled to fit the column, centered on its page, drawn upright.
        let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
        #expect(frame.visibleRange == page.range)
        let rect = try #require(frame.pictures.first?.rect)
        #expect(frame.pictures.first?.name == "tall.png")
        let column = Fixture.phone.textRect
        #expect(rect.width <= column.width && rect.height <= column.height)
        #expect(rect.height > column.height * 0.9)
        let line = try #require(frame.lines.first?.rect)
        #expect(abs((line.minY - column.minY) - (column.maxY - line.maxY)) <= 1)
        #expect(rect.minY >= line.minY - 1 && rect.maxY <= line.maxY + 1)
        // What a reader decodes it for: the size it is drawn at.
        let shown = try #require(text.pictures.values.first)
        #expect(text.displaySize(of: shown, in: Fixture.phone) == rect.size)
        let drawn = DrawnPage(frame, pictures: ["tall.png": picture])
        let top = drawn.pixel(x: Int(line.midX), y: Int(line.minY) + 20)
        let bottom = drawn.pixel(x: Int(line.midX), y: Int(line.minY + rect.height) - 20)
        #expect(top.red > 200 && top.green < 60)
        #expect(bottom.green > 200 && bottom.red < 60)
    }

    @Test func aSmallPictureStaysInTheText() async throws {
        let content = ChapterContent(
            title: "T", text: "图前的一段文字\n\u{FFFC}\n图后",
            attachments: [.init(utf16Offset: 8, resourceName: "small.png")])
        let text = Fixture.text(content, images: ["small.png": Fixture.image(width: 120, height: 80)])
        let pagination = await PageLayoutEngine().pagination(of: text, in: Fixture.phone)
        #expect(pagination.pages.count == 1)
        let frame = PageFrame(text: text, page: pagination.pages[0], spec: Fixture.phone)
        let rect = try #require(frame.pictures.first?.rect)
        #expect(rect.size == CGSize(width: 120, height: 80))
        #expect(text.pictures.values.map { text.displaySize(of: $0, in: Fixture.phone) } == [rect.size])
        // Centered on its line, in page coordinates.
        #expect(abs(rect.midX - Fixture.phone.textRect.midX) <= 1)
    }

    @Test func aLineTallerThanThePageStillGetsAPage() async {
        let tiny = PageSpec(size: CGSize(width: 200, height: 20), insets: PageInsets())
        let text = Fixture.text(size: 40)
        let pagination = await PageLayoutEngine().pagination(of: text, in: tiny, around: text.length / 2)
        Self.expectCovers(pagination, text)
        let frame = PageFrame(text: text, page: pagination.pages[0], spec: tiny)
        #expect(frame.visibleRange == pagination.pages[0].range)
    }

    @Test func anEmptyChapterIsOneEmptyPage() async {
        let text = Fixture.text(ChapterContent(title: "T", text: ""))
        let pagination = await PageLayoutEngine().pagination(of: text, in: Fixture.phone)
        #expect(pagination.pages == [Page(range: 0..<0)])
        #expect(pagination.isComplete)
        #expect(pagination.pageIndex(containing: 0) == 0)
    }

    @Test func pageIndexClampsAndWaitsForPagesNotLaidOut() {
        let pages = [Page(range: 10..<20), Page(range: 20..<30)]
        let partial = Pagination(pages: pages, chapterLength: 50)
        #expect(partial.pageIndex(containing: 10) == 0)
        #expect(partial.pageIndex(containing: 29) == 1)
        #expect(partial.pageIndex(containing: 5) == nil)
        #expect(partial.pageIndex(containing: 30) == nil)
        let complete = Pagination(pages: [Page(range: 0..<10)] + pages + [Page(range: 30..<50)], chapterLength: 50)
        #expect(complete.pageIndex(containing: 50) == 3)
        #expect(complete.pageIndex(containing: 900) == 3)
        #expect(complete.pageIndex(containing: -4) == 0)
    }
}
