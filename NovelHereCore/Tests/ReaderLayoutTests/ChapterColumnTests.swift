import CoreGraphics
import CoreModel
import Foundation
import Testing
@testable import ReaderLayout

/// A chapter as one tall column for Scroll and Scroll (Infinite) (PLAN 4.5): laid out from
/// the anchor outward, it equals one frame of the whole chapter; its reports only grow; its
/// slices tile it.
@Suite struct ChapterColumnTests {
    static let anchorShares = [0, 0.5, 1.0]

    /// From the start, the middle and the end, with headings that have space before them
    /// and pictures in and between the paragraphs: the same lines as the whole chapter set
    /// in one frame, at the same places up to a constant. Stretches stacked a computed gap
    /// apart drift by about a point per join and fail this.
    @Test(arguments: ColumnFixture.Kind.allCases, anchorShares)
    func theColumnIsOneFrameOfTheWholeChapter(_ kind: ColumnFixture.Kind, anchorShare: Double) throws {
        let text = ColumnFixture.text(kind)
        let reference = ColumnFixture.wholeChapter(text)
        let anchor = Int(Double(text.length - 1) * anchorShare)
        let (reports, result) = ColumnFixture.reports(text, around: anchor)
        let column = try #require(result)
        #expect(reports.count >= 3)
        #expect(column.isComplete)
        #expect(column.chapterLength == text.length)
        #expect(column.lineSpacing == text.style.lineSpacing)
        #expect(column.lines.map(\.range) == reference.map(\.range))
        let constant = reference[0].baseline - column.lines[0].baseline
        var worst: CGFloat = 0
        for (line, expected) in zip(column.lines, reference) {
            worst = max(worst, abs(line.baseline + constant - expected.baseline))
            worst = max(worst, abs(line.top + constant - expected.top), abs(line.bottom + constant - expected.bottom))
        }
        #expect(worst <= 0.01, "\(kind) from \(anchorShare): off by \(worst) pt")
        // y = 0 is the top of the anchor paragraph's first line.
        let paragraph = text.paragraphs.start(containing: anchor)
        #expect(column.lines.first { $0.range.lowerBound == paragraph }?.top == 0)
    }

    /// Each report holds the one before it, every line where it was; the first holds the
    /// anchor's line and whole paragraphs at least `firstReach` either way; the last is the
    /// complete column.
    @Test(arguments: anchorShares)
    func reportsOnlyGrowAndKeepEveryLineWhereItWas(anchorShare: Double) throws {
        let text = ColumnFixture.text(.headings)
        let anchor = Int(Double(text.length - 1) * anchorShare)
        let (reports, result) = ColumnFixture.reports(text, around: anchor)
        let first = try #require(reports.first)
        #expect(first.lineIndex(containing: anchor) != nil)
        let reach = ColumnLayoutJob.firstReach
        #expect(first.lines.first!.range.lowerBound <= max(anchor - reach, 0))
        #expect(first.lines.last!.range.upperBound >= min(anchor + reach, text.length))
        let starts = Set(text.paragraphs.starts)
        #expect(starts.contains(first.lines.first!.range.lowerBound))
        #expect(first.lines.last!.range.upperBound == text.length || starts.contains(first.lines.last!.range.upperBound))
        for (earlier, later) in zip(reports, reports.dropFirst()) {
            let start = try #require(later.lines.firstIndex(of: earlier.lines[0]))
            #expect(Array(later.lines[start..<(start + earlier.lines.count)]) == earlier.lines)
            #expect(later.lines.count > earlier.lines.count)
        }
        for column in reports {
            for (line, next) in zip(column.lines, column.lines.dropFirst()) {
                #expect(line.range.upperBound == next.range.lowerBound)
            }
        }
        #expect(reports.last == result)
        #expect(result?.isComplete == true)
        #expect(reports.dropLast().allSatisfy { !$0.isComplete })
        // A report every `reportInterval` units laid out, besides the first and the last.
        #expect(reports.count <= 2 + text.length / ColumnLayoutJob.reportInterval)
    }

    /// A chapter that runs on from this one goes its paragraph gap below it: what the
    /// column itself leaves between two body paragraphs, within a point.
    @Test func theParagraphGapIsTheGapBetweenBodyParagraphs() throws {
        let text = ColumnFixture.text(.plain, repeats: 2)
        let column = ColumnFixture.column(text)
        let starts = Set(text.paragraphs.starts)
        let gaps = zip(column.lines, column.lines.dropFirst()).dropFirst(2).compactMap { line, next in
            starts.contains(next.range.lowerBound) ? next.top - line.bottom : nil
        }
        #expect(gaps.count > 10)
        for gap in gaps {
            #expect(abs(gap - column.paragraphGap) < 1, "gap \(gap), column \(column.paragraphGap)")
        }
    }

    @Test func aShortChapterIsReportedOnceComplete() throws {
        let content = ChapterContent(title: "T", text: Fixture.passages.prefix(30).joined(separator: "\n"))
        let text = Fixture.text(content)
        #expect(text.length < ColumnLayoutJob.firstReach * 2)
        let (reports, result) = ColumnFixture.reports(text, around: text.length / 2)
        #expect(reports.count == 1)
        #expect(reports.first == result)
        #expect(result?.isComplete == true)
    }

    /// A canceled layout stops and has no result, so the engine keeps nothing of it.
    @Test func aCanceledLayoutStops() async {
        let text = ColumnFixture.text(.plain)
        let outcome = await Task { () -> (result: ChapterColumn?, reports: Int) in
            let job = ColumnLayoutJob(text: text, spec: Fixture.phone)
            var reports = 0
            let result = job.run(anchor: text.length / 2) { _ in
                reports += 1
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return (result, reports)
        }.value
        #expect(outcome.result == nil)
        #expect(outcome.reports == 1)
    }

    @Test func anEmptyChapterIsACompleteColumnWithoutLines() throws {
        let text = Fixture.text(ChapterContent(title: "T", text: ""))
        let (reports, result) = ColumnFixture.reports(text, around: 0)
        let column = try #require(result)
        #expect(reports == [column])
        #expect(column.lines.isEmpty)
        #expect(column.reachesStart && column.reachesEnd && column.isComplete)
        #expect(column.top == 0 && column.bottom == 0)
        #expect(column.lineIndex(containing: 0) == nil)
        #expect(column.slices(overlapping: -1000..<1000, height: 400).isEmpty)
    }

    @Test func aOneLineChapterIsOneSlice() throws {
        let text = Fixture.text(ChapterContent(title: "T", text: "一行"))
        let column = ColumnFixture.column(text, around: 1)
        #expect(column.lines.count == 1)
        #expect(column.isComplete)
        let line = column.lines[0]
        #expect(line.top == 0)
        #expect(column.lineIndex(containing: 0) == 0 && column.lineIndex(containing: 2) == 0)
        let slices = column.slices(overlapping: -1000..<1000, height: 400)
        let spacing = text.style.lineSpacing
        #expect(slices == [
            ColumnSliceRange(
                index: 0, lines: 0..<1,
                band: (line.top - spacing / 2).rounded(.down)..<(line.bottom + spacing / 2).rounded(.up), isFinal: true),
        ])
    }

    // MARK: - Lookup

    static let lookupLines = [
        ColumnLine(range: 0..<10, top: 0, bottom: 20, baseline: 16),
        ColumnLine(range: 10..<25, top: 30, bottom: 50, baseline: 46),
        ColumnLine(range: 25..<40, top: 60, bottom: 80, baseline: 76),
    ]

    @Test func lineIndexClampsAndWaitsForLinesNotLaidOut() {
        let complete = ChapterColumn(lines: Self.lookupLines, chapterLength: 40)
        #expect(complete.lineIndex(containing: -5) == 0)
        #expect(complete.lineIndex(containing: 9) == 0)
        #expect(complete.lineIndex(containing: 10) == 1)
        #expect(complete.lineIndex(containing: 39) == 2)
        #expect(complete.lineIndex(containing: 40) == 2)
        #expect(complete.lineIndex(containing: 400) == 2)
        let partial = ChapterColumn(lines: [Self.lookupLines[1]], chapterLength: 40)
        #expect(!partial.reachesStart && !partial.reachesEnd)
        #expect(partial.lineIndex(containing: 9) == nil)
        #expect(partial.lineIndex(containing: 10) == 0)
        #expect(partial.lineIndex(containing: 24) == 0)
        #expect(partial.lineIndex(containing: 25) == nil)
        #expect(partial.lineIndex(containing: 40) == nil)
    }

    @Test func firstLineAtOrBelowFindsTheFirstTopThere() {
        let column = ChapterColumn(lines: Self.lookupLines, chapterLength: 40)
        #expect(column.firstLine(atOrBelow: -100) == 0)
        #expect(column.firstLine(atOrBelow: 0) == 0)
        #expect(column.firstLine(atOrBelow: 0.5) == 1)
        #expect(column.firstLine(atOrBelow: 30) == 1)
        #expect(column.firstLine(atOrBelow: 59.9) == 2)
        #expect(column.firstLine(atOrBelow: 60.1) == nil)
        #expect(ChapterColumn(lines: [], chapterLength: 0).firstLine(atOrBelow: 0) == nil)
    }

    // MARK: - Slices

    /// Every line in exactly one slice, by its top; neighbor bands share their edges, whole
    /// points halfway across the gap; the chapter's ends half a line spacing beyond; and a
    /// band asked for gets exactly the slices that meet it.
    @Test(arguments: [ColumnFixture.Kind.plain, .tallPictures])
    func slicesTileTheColumn(_ kind: ColumnFixture.Kind) throws {
        let text = ColumnFixture.text(kind)
        let column = ColumnFixture.column(text, around: text.length / 2)
        let height: CGFloat = 400
        let all = column.slices(overlapping: (column.top - 100)..<(column.bottom + 100), height: height)
        #expect(all.flatMap { Array($0.lines) } == Array(column.lines.indices))
        #expect(all.allSatisfy { $0.isFinal })
        for slice in all {
            for index in slice.lines {
                #expect(Int((column.lines[index].top / height).rounded(.down)) == slice.index)
            }
            #expect(slice.band.lowerBound == slice.band.lowerBound.rounded())
            #expect(slice.band.upperBound == slice.band.upperBound.rounded())
        }
        for (slice, next) in zip(all, all.dropFirst()) {
            #expect(slice.band.upperBound == next.band.lowerBound)
            #expect(next.index > slice.index)
            let above = column.lines[slice.lines.upperBound - 1]
            let below = column.lines[next.lines.lowerBound]
            #expect(next.band.lowerBound == ((above.bottom + below.top) / 2).rounded())
        }
        let spacing = text.style.lineSpacing
        #expect(all.first?.band.lowerBound == (column.top - spacing / 2).rounded(.down))
        #expect(all.last?.band.upperBound == (column.bottom + spacing / 2).rounded(.up))
        if kind == .tallPictures {
            // A picture taller than a slice leaves runs of k without a slice.
            #expect(zip(all, all.dropFirst()).contains { $1.index > $0.index + 1 })
        }

        for lower in stride(from: column.top - 50, to: column.bottom + 50, by: 211.3) {
            for length: CGFloat in [0.5, 1, 399.7, 1500] {
                let band = lower..<(lower + length)
                #expect(column.slices(overlapping: band, height: height) == all.filter { $0.band.overlaps(band) }, "\(band)")
            }
        }
        #expect(column.slices(overlapping: (column.bottom + 50)..<(column.bottom + 500), height: height).isEmpty)
    }

    /// While the column grows, a final slice keeps its lines and band, and a slice at an
    /// edge not laid out yet is not final.
    @Test func finalSlicesStayAsTheColumnGrows() throws {
        let text = ColumnFixture.text(.headings)
        let (reports, _) = ColumnFixture.reports(text, around: text.length / 2)
        #expect(reports.count >= 3)
        struct Seen: Equatable {
            let ranges: [Range<Int>]
            let band: Range<CGFloat>
            let index: Int
        }
        func seen(_ slice: ColumnSliceRange, in column: ChapterColumn) -> Seen {
            Seen(ranges: slice.lines.map { column.lines[$0].range }, band: slice.band, index: slice.index)
        }
        var final: [Int: Seen] = [:]
        for column in reports {
            let slices = column.slices(overlapping: (column.top - 10)..<(column.bottom + 10), height: 400)
            if !column.isComplete {
                #expect(slices.first?.isFinal == false || column.reachesStart)
                #expect(slices.last?.isFinal == false || column.reachesEnd)
            }
            for slice in slices where slice.isFinal {
                let now = seen(slice, in: column)
                if let before = final[slice.index] { #expect(before == now, "slice \(slice.index)") }
                final[slice.index] = now
            }
        }
        #expect(final.count > 20)
    }
}
