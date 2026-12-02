import CoreGraphics
import CoreModel
import Foundation
import Testing
@testable import ReaderLayout

/// What drawing pages with marks costs when the book's colors are under them, which draws
/// the marked text again fitted to the mark (`PageFrame.redrawBookColors`): 40 pages of a
/// chapter with a colored phrase in every paragraph, each drawn at the screen's scale with
/// the sentence read aloud and a search hit over colored text, against the same pages with
/// the marks over the theme's text alone. Timed in the drawing thread's own processor time,
/// the fastest of a few runs, so other work on the machine weighs little; printed for the
/// record (about 1.2 times on the Mac), with a generous assert.
@Suite(.serialized) struct MarkDrawingTimingTests {
    static let runs = 5
    static let pageCount = 40

    /// The processor time this thread has used, in milliseconds.
    static func threadTime() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) * 1_000 + Double(time.tv_nsec) / 1e6
    }

    /// The fastest of `runs` drawings of every page with its marks, at 3x, in milliseconds.
    static func drawingTime(_ frames: [PageFrame], marks: (PageFrame) -> [PageHighlight]) -> Double {
        let highlights = frames.map(marks)
        let scale: CGFloat = 3
        let size = Fixture.phone.size
        let context = Fixture.bitmap(width: Int(size.width * scale), height: Int(size.height * scale))
        var fastest = Double.infinity
        for _ in 0..<runs {
            let start = threadTime()
            for (frame, highlights) in zip(frames, highlights) {
                context.saveGState()
                context.translateBy(x: 0, y: size.height * scale)
                context.scaleBy(x: scale, y: -scale)
                frame.draw(in: context, highlights: highlights)
                context.restoreGState()
            }
            fastest = min(fastest, threadTime() - start)
        }
        return fastest
    }

    @Test(arguments: [ReaderTheme.paper, .dark])
    func drawingFortyPagesWithMarks(theme: ReaderTheme) async throws {
        let chapter = MarkedChapter.long
        let text = Fixture.formatted(chapter.content, theme: theme)
        let pages = await PageLayoutEngine().pagination(of: text, in: Fixture.phone).pages
        try #require(pages.count >= Self.pageCount)
        let frames = pages.prefix(Self.pageCount).map { PageFrame(text: text, page: $0, spec: Fixture.phone) }
        let palette = theme.palette
        // The sentence read aloud and a search hit of a few characters in it, over the first
        // colored phrase on the page; and over the page's first sentence of the theme's text.
        func marks(in sentences: [Range<Int>], on frame: PageFrame) -> [PageHighlight] {
            guard let range = sentences.first(where: { frame.visibleRange.contains($0.lowerBound) }),
                let sentence = text.sentenceRange(containing: range.lowerBound)
            else { return [] }
            return [
                PageHighlight(range: sentence, color: palette.listeningHighlight.cgColor),
                PageHighlight(range: (range.lowerBound + 2)..<(range.lowerBound + 6), color: palette.searchHighlight.cgColor),
            ]
        }
        let colored = Self.drawingTime(frames) { marks(in: chapter.colored, on: $0) }
        let plain = Self.drawingTime(frames) { marks(in: chapter.plain, on: $0) }
        let ratio = colored / plain
        print(
            "ReaderLayout mark drawing [\(theme)]: \(Self.pageCount) pages with marks over the book's colors "
                + String(format: "%.1f ms, over the theme's text %.1f ms; ratio %.2f", colored, plain, ratio))
        #expect(ratio < 2)
    }
}
