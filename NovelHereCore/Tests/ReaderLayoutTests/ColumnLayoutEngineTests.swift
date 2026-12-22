import CoreGraphics
import CoreModel
import Foundation
import Testing
@testable import ReaderLayout

/// The columns the scrolling reader lays out, off the main actor and kept (PLAN 4.5 Scroll
/// and Scroll (Infinite)): progressive reports, a kept column served at once, at most eight
/// kept, anything that moves a character another layout.
@Suite struct ColumnLayoutEngineTests {
    static let chapter = Fixture.chapter(repeats: 30)

    @Test func theStreamYieldsTheReportsAndEndsComplete() async throws {
        let engine = ColumnLayoutEngine()
        let text = Fixture.text(Self.chapter)
        let reports = await engine.columns(of: text, in: Fixture.phone, around: text.length / 2)
        #expect(reports.count >= 3)
        #expect(reports.last?.isComplete == true)
        #expect(reports.first?.lineIndex(containing: text.length / 2) != nil)
        #expect(reports.last == ColumnFixture.column(text, around: text.length / 2))
    }

    @Test func aKeptColumnIsServedAtOnceWhateverItsAnchor() async throws {
        let engine = ColumnLayoutEngine()
        let text = Fixture.text(Self.chapter)
        let laidOut = try #require(await engine.columns(of: text, in: Fixture.phone, around: 400).last)
        #expect(await engine.columns(of: text, in: Fixture.phone, around: text.length - 10) == [laidOut])
        #expect(await engine.cachedLayout(of: text, in: Fixture.phone) == laidOut)
        // Colors, keeping the screen on and the page turn change no line.
        let dark = Fixture.text(Self.chapter, appearance: ReaderAppearance(themes: ReaderThemes(both: .dark), pageTurn: .infiniteScroll))
        #expect(await engine.columns(of: dark, in: Fixture.phone, around: 0) == [laidOut])
        #expect(await engine.cachedLayout(of: dark, in: Fixture.phone) == laidOut)
        #expect(await engine.layoutsStarted == 1)
    }

    @Test func anotherPageOrTypeIsAnotherLayout() async throws {
        let engine = ColumnLayoutEngine()
        let text = Fixture.text(Self.chapter)
        _ = await engine.columns(of: text, in: Fixture.phone, around: 0)
        #expect(await engine.cachedLayout(of: text, in: Fixture.phoneLandscape) == nil)
        var inset = Fixture.phone
        inset.insets.top += 1
        #expect(await engine.cachedLayout(of: text, in: inset) == nil)
        #expect(await engine.cachedLayout(of: Fixture.text(Self.chapter, size: 20), in: Fixture.phone) == nil)
        _ = await engine.columns(of: text, in: Fixture.phoneLandscape, around: 0)
        #expect(await engine.layoutsStarted == 2)
        #expect(await engine.cachedLayout(of: text, in: Fixture.phone) != nil)
        #expect(await engine.cachedLayout(of: text, in: Fixture.phoneLandscape) != nil)
    }

    @Test func theLeastRecentlyUsedOfEightIsDropped() async {
        let engine = ColumnLayoutEngine()
        #expect(ColumnLayoutEngine.defaultCacheLimit == 8)
        let texts = (0..<9).map { Fixture.text(size: 19 + Double($0)) }
        for text in texts.prefix(8) { _ = await engine.columns(of: text, in: Fixture.phone, around: 0) }
        // Used just now: the second is dropped next.
        #expect(await engine.cachedLayout(of: texts[0], in: Fixture.phone) != nil)
        _ = await engine.columns(of: texts[8], in: Fixture.phone, around: 0)
        #expect(await engine.cachedLayout(of: texts[1], in: Fixture.phone) == nil)
        for text in [texts[0]] + texts[2...] {
            #expect(await engine.cachedLayout(of: text, in: Fixture.phone) != nil)
        }
        #expect(await engine.layoutsStarted == 9)
    }

    @Test func releasingMemoryForgetsTheKeptColumns() async {
        let engine = ColumnLayoutEngine()
        let text = Fixture.text()
        _ = await engine.columns(of: text, in: Fixture.phone, around: 0)
        await engine.releaseMemory()
        #expect(await engine.cachedLayout(of: text, in: Fixture.phone) == nil)
        _ = await engine.columns(of: text, in: Fixture.phone, around: 0)
        #expect(await engine.layoutsStarted == 2)
    }
}

extension ColumnLayoutEngine {
    /// Every report of one layout, the last complete.
    func columns(of text: ChapterText, in spec: PageSpec, around anchor: Int) async -> [ChapterColumn] {
        var result: [ChapterColumn] = []
        for await column in layout(text, in: spec, around: anchor) { result.append(column) }
        return result
    }
}
