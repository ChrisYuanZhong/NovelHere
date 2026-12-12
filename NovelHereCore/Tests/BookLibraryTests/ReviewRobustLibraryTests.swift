import CoreModel
import Darwin
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import Testing
@testable import BookLibrary

/// Review probes (robustness lens): imports and re-imports that overlap other library work.
@Suite struct ReviewRobustLibraryTests {
    /// Blocks the importing thread at one progress stage until `count` imports have reached
    /// it (at most 5 s), so that both are past the duplicate check before either inserts.
    final class Barrier: Sendable {
        private let arrived = Mutex(0)
        let count: Int

        init(count: Int) {
            self.count = count
        }

        func arriveAndWait() {
            arrived.withLock { $0 += 1 }
            for _ in 0..<5_000 where arrived.withLock({ $0 }) < count {
                usleep(1_000)
            }
        }
    }

    /// The same file picked twice in quick succession (or shared twice): PLAN 2 / the
    /// library's doc say a file equal to a book's source is `.duplicate(of:)`.
    @Test func twoImportsOfOneFileAtOnceMakeOneBook() async throws {
        let fixture = try LibraryFixture()
        let url = try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "山路.txt")
        let library = fixture.library
        let barrier = Barrier(count: 2)
        let progress: @Sendable (ImportProgress) -> Void = { report in
            if report.stage == .converting, report.convertedChapters == 0 { barrier.arriveAndWait() }
        }
        async let first = library.importBook(from: url, progress: progress)
        async let second = library.importBook(from: url, progress: progress)
        let results = try await [first, second]

        let imported = results.filter { if case .imported = $0 { true } else { false } }
        #expect(imported.count == 1, "both imports passed the duplicate check: \(results.map(\.book.id))")
        let rows = try fixture.database.books.books()
        #expect(rows.count == 1)
        #expect(fixture.bookDirectories.count == 1)
        // The other one is the duplicate of that book, and left nothing staged.
        #expect(results.map(\.book.id) == rows.map(\.id) + rows.map(\.id))
        #expect(fixture.stagedEntries.isEmpty)
    }

    /// A re-import that is converting while the user deletes the book: the doc of
    /// `reimport` says a book that does not exist is `.unknownBook`, and nothing of it stays.
    @Test func aReimportOfABookDeletedMeanwhileIsUnknownBook() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(
            try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "山路.txt"))
        let updated = try fixture.write(try SampleText.data(SampleText.simplifiedUpdated, .utf8), named: "新版.txt")
        let library = fixture.library
        let reached = Mutex(false)
        let proceed = Mutex(false)
        let reimport = Task {
            try await library.reimport(bookID: book.id, from: updated, progress: { report in
                guard report.stage == .writing else { return }
                reached.withLock { $0 = true }
                for _ in 0..<5_000 where !proceed.withLock({ $0 }) { usleep(1_000) }
            })
        }
        for _ in 0..<5_000 where !reached.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(1))
        }
        try await library.deleteBook(id: book.id)
        proceed.withLock { $0 = true }
        let result = await reimport.result

        let failure: BookImportFailure? = if case .failure(let error) = result { error as? BookImportFailure } else { nil }
        #expect(failure == .unknownBook)
        #expect(try fixture.database.books.books().isEmpty)
        #expect(fixture.bookDirectories.isEmpty)
        #expect(fixture.stagedEntries.isEmpty)
    }

    /// The memory a large TXT takes while it is imported, against the TXT size limit
    /// (`BookImportOptions.defaultMaxTXTBytes`; the numbers are in
    /// docs/spikes/txt-import-memory.md). Peak `phys_footprint` over the import, sampled
    /// every 5 ms. Opt-in (NH_REVIEW_MEMORY=1): it writes a file of NH_REVIEW_MEMORY_MB
    /// megabytes (40) in NH_REVIEW_MEMORY_ENCODING ("gb18030" or "utf-8"), chapters of
    /// about NH_REVIEW_MEMORY_CHAPTER characters (5,000, as in a web novel).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NH_REVIEW_MEMORY"] == "1"))
    func theMemoryOfALargeTXTImport() async throws {
        let environment = ProcessInfo.processInfo.environment
        let megabytes = environment["NH_REVIEW_MEMORY_MB"].flatMap(Int.init) ?? 40
        let chapterLength = environment["NH_REVIEW_MEMORY_CHAPTER"].flatMap(Int.init) ?? 5_000
        let encoding = environment["NH_REVIEW_MEMORY_ENCODING"] == "utf-8" ? String.Encoding.utf8 : SampleText.gb18030
        let fixture = try LibraryFixture()
        // A heading, then paragraphs.
        let paragraphs = SampleText.simplified.split(separator: "\n").filter { !$0.hasPrefix("第") && $0.count > 20 }
        var body = ""
        var next = 0
        while body.count < chapterLength {
            body += paragraphs[next % paragraphs.count] + "\n"
            next += 1
        }
        let target = megabytes << 20
        let url = fixture.directory.input.appendingPathComponent("large.txt")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        var written = 0
        var number = 0
        while written < target {
            number += 1
            let chapter = try SampleText.data("第\(number)章 山路\n" + body, encoding)
            try handle.write(contentsOf: chapter)
            written += chapter.count
        }
        try handle.close()
        let baseline = Self.footprint()
        let peak = Mutex(baseline)
        let done = Mutex(false)
        let sampler = Thread {
            while !done.withLock({ $0 }) {
                let now = Self.footprint()
                peak.withLock { $0 = max($0, now) }
                usleep(5_000)
            }
        }
        sampler.start()
        let clock = ContinuousClock()
        let options = BookImportOptions(maxSourceBytes: .max, maxTXTBytes: .max)
        let spent = try await clock.measure { _ = try await fixture.library.importBook(from: url, options: options) }
        done.withLock { $0 = true }
        let rise = peak.withLock { $0 } - baseline
        print("review-robust: \(written >> 20) MB \(encoding == .utf8 ? "UTF-8" : "GB18030") import (\(number) chapters): \(spent), peak footprint +\(rise >> 20) MB over \(baseline >> 20) MB")
    }

    static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }
}
