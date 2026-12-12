import CoreModel
import Darwin
import Foundation
import Testing
@testable import PDFImport

/// A generated 500-page book: how long opening and converting take, and that running heads
/// and page numbers are gone from every chapter at that length.
@Suite struct PerformanceTests {
    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    static func seconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    @Test(.timeLimit(.minutes(5))) func fiveHundredPages() throws {
        var clock = ContinuousClock.now
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        typesetter.header = { $0 % 2 == 0 ? "THE GENERATED BOOK" : "Generated Chapters \($0)" }
        var chapters = 0
        while writer.pageCount < 500 {
            chapters += 1
            typesetter.set([.pageBreak, .heading("Chapter \(chapters)")] + (0..<6).flatMap { _ in SampleText.english.map { .paragraph($0) } })
        }
        let data = writer.finish()
        let pageCount = writer.pageCount
        let generation = Self.seconds(since: clock)

        try PDFFixtures.withFile(data) { url in
            let before = Self.footprint()
            clock = .now
            let book = try PDFBook(url: url)
            let open = Self.seconds(since: clock)
            clock = .now
            let count = book.chapterCount
            let analysis = Self.seconds(since: clock)
            clock = .now
            var characters = 0
            for index in 0..<count {
                let chapter = try book.chapter(at: index)
                characters += chapter.text.utf16.count
                #expect(chapter.text.hasPrefix("Chapter \(index + 1)\n"))
                #expect(!chapter.text.contains("GENERATED"))
                #expect(!chapter.text.contains("Generated Chapters"))
                #expect(!chapter.text.contains("\n\(index + 2)\n"))
            }
            let toc = book.toc
            let building = Self.seconds(since: clock)
            let after = Self.footprint()
            #expect(count == chapters)
            #expect(toc.count == chapters)
            #expect(open < 1)
            #expect(analysis + building < 60)
            print(String(
                format: "PDF timing: %d pages, %d chapters, %d characters (%.1f MB file); generated %.2f s; open %.3f s; first chapterCount (all pages read) %.2f s; %d chapters built and toc %.2f s; footprint +%.0f MB",
                pageCount, count, characters, Double(data.count) / 1_048_576, generation, open, analysis, count, building,
                Double(after > before ? after - before : 0) / 1_048_576))
        }
    }
}
