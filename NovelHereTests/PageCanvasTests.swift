import CoreGraphics
import CoreModel
import ReaderLayout
import Testing
import UIKit
@testable import NovelHere

/// A page's bitmap: there as the page comes on screen, shared with the same page made ahead,
/// and never one with other marks, but where a sliding page's marks may follow.
@MainActor
struct PageCanvasTests {
    private static let spec = PageSpec(
        size: CGSize(width: 200, height: 300), insets: PageInsets(top: 10, left: 10, bottom: 10, right: 10))
    private let text = ChapterText(
        content: ChapterContent(title: "One", text: "A first sentence. A second sentence."), appearance: ReaderAppearance(),
        palette: ReaderTheme.paper.palette)

    private func makeCanvas(listening: Range<Int>? = nil) -> PageCanvasView {
        let canvas = PageCanvasView()
        canvas.markColors = ReaderMarkColors(ReaderTheme.paper.palette)
        canvas.marks.listening = listening
        let frame = PageFrame(text: text, page: Page(range: 0..<text.length), spec: Self.spec)
        canvas.page = PageCanvasView.LaidOutPage(frame: frame, text: text, spec: Self.spec)
        return canvas
    }

    @Test func aPageComingOnScreenHasItsBitmapAtOnce() {
        let canvas = makeCanvas()
        #expect(canvas.layer.contents == nil)
        canvas.isOnScreen = true
        #expect(canvas.layer.contents != nil)
        // On screen before its chapter was laid out: drawn as it is.
        let late = PageCanvasView()
        late.isOnScreen = true
        #expect(late.layer.contents == nil)
        late.page = canvas.page
        #expect(late.layer.contents != nil)
    }

    @Test func aTurnTakesTheBitmapOfThePageMadeAhead() {
        let ahead = makeCanvas(listening: 0..<17)
        let page = makeCanvas(listening: 0..<17)
        #expect(!page.adopt(from: ahead))
        ahead.drawIfNeeded()
        #expect(page.adopt(from: ahead))
        #expect(page.layer.contents != nil)
    }

    @Test func aBitmapWithOtherMarksIsNotTaken() {
        let ahead = makeCanvas(listening: 0..<17)
        ahead.drawIfNeeded()
        let page = makeCanvas(listening: 18..<36)
        #expect(!page.adopt(from: ahead))
        #expect(page.layer.contents == nil)
        // The voice went on after the page made ahead was drawn, and its new bitmap is not
        // there yet.
        ahead.marks.listening = 18..<36
        #expect(!page.adopt(from: ahead))
    }

    @Test func aSlidingPageTakesABitmapWithOtherMarksAndDrawsItsOwn() async throws {
        let ahead = makeCanvas()
        ahead.drawIfNeeded()
        let page = makeCanvas(listening: 0..<17)
        page.marksMayFollow = true
        #expect(page.adopt(from: ahead))
        let before = try #require(page.layer.contents as AnyObject?)
        // Coming on screen keeps it: nothing is drawn on the main actor.
        page.isOnScreen = true
        #expect(page.layer.contents as AnyObject? === before)
        // Its own, with the marks, follows.
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while page.layer.contents as AnyObject? === before, clock.now < deadline { await Task.yield() }
        #expect(page.layer.contents as AnyObject? !== before)
        // Another text's bitmap is never taken.
        let other = PageCanvasView()
        other.marksMayFollow = true
        #expect(!other.adopt(from: ahead))
    }

    @Test func thePicturesKeptFollowThePage() {
        // 180 by 300 points at 2x: 360 by 600 pixels of 4 bytes, for each page kept.
        #expect(
            ChapterTextLoader.pictureBytes(on: Self.spec, scale: 2) == 360 * 600 * 4 * ChapterTextLoader.keptPicturePages)
    }
}
