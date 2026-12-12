import Foundation
import Testing
import CoreModel
@testable import EPUBImport

/// How long converting every chapter of the owner's test book takes (decision 70 asks that
/// the book's styles add little to it). Prints the best of a few passes, as wall time and as
/// the thread's CPU time (steadier on a busy machine); skipped without the book.
@Suite struct ConversionTimingTests {
    @Test(.enabled(if: LocalTestBook.isAvailable))
    func convertsEveryChapterOfTheTestBook() throws {
        let clock = ContinuousClock()
        var bestWall: Duration?
        var bestCPU: Double?
        var bestInstructions: UInt64?
        var units = 0
        var runs = 0
        var chapters = 0
        let passes = Int(ProcessInfo.processInfo.environment["NOVELHERE_TIMING_PASSES"] ?? "") ?? 3
        for _ in 0..<max(passes, 1) {
            let book = try EPUBBook(url: LocalTestBook.url)
            chapters = book.chapterCount
            let cpuStart = Self.threadCPUTime()
            let instructionsStart = Self.instructions()
            let wall = try clock.measure {
                units = 0
                runs = 0
                for index in 0..<book.chapterCount {
                    let chapter = try book.chapter(at: index)
                    units += chapter.text.utf16.count
                    runs += chapter.styleRuns.count
                }
            }
            let instructions = Self.instructions() &- instructionsStart
            let cpu = Self.threadCPUTime() - cpuStart
            bestWall = bestWall.map { min($0, wall) } ?? wall
            bestCPU = bestCPU.map { min($0, cpu) } ?? cpu
            bestInstructions = bestInstructions.map { min($0, instructions) } ?? instructions
        }
        print("""
            [Timing] convert \(chapters) chapters: best wall \(bestWall ?? .zero), \
            best thread CPU \(String(format: "%.3f", bestCPU ?? 0)) s, \
            instructions \(String(format: "%.3f", Double(bestInstructions ?? 0) / 1e9)) G, \
            utf16: \(units), style runs: \(runs)
            """)
        #expect(units > 2_600_000)
    }

    /// Instructions the process has retired: the work done, whatever else the machine is doing.
    /// macOS only (`proc_pid_rusage` is not in the iOS SDK); 0 elsewhere.
    static func instructions() -> UInt64 {
        #if os(macOS)
            var info = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
                }
            }
            return result == 0 ? info.ri_instructions : 0
        #else
            return 0
        #endif
    }

    /// Seconds of CPU the calling thread has used.
    static func threadCPUTime() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
    }
}
