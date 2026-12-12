import CoreModel
import Foundation
import Testing
@testable import MOBIImport

/// Seeded random damage to every fixture: the reader must throw or return, never trap or
/// hang. A failure names the fixture and the iteration, so it can be replayed with the seed.
@Suite struct MOBIFuzzTests {
    /// Per fixture; `NOVELHERE_MOBI_FUZZ_ITERATIONS` runs more (a longer search, by hand).
    static let iterations = ProcessInfo.processInfo.environment["NOVELHERE_MOBI_FUZZ_ITERATIONS"].flatMap { Int($0) } ?? 300
    static let names = Fixtures.all.map(\.name)

    /// Values that break assumptions: zero, one, bytes and words at their edges, the "none"
    /// all-ones value.
    static let interesting = [0, 1, 2, 0x7F, 0x80, 0xFF, 0x100, 0xFFFF, 0x1_0000, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF]

    @Test(.timeLimit(.minutes(10)), arguments: names)
    func mutationsNeverTrapOrHang(name: String) throws {
        let original = try #require(Fixtures.all.first { $0.name == name }).data
        let database = try PalmDatabase(data: original)
        let records = (0..<database.recordCount).compactMap(database.recordRange)
        var rng = SplitMix64(seed: UInt64(name.utf8.reduce(17) { $0 &* 31 &+ Int($1) }.magnitude))
        for _ in 0..<Self.iterations {
            var bytes = [UInt8](original)
            for _ in 0..<Int.random(in: 1...6, using: &rng) {
                Self.mutate(&bytes, records: records, using: &rng)
            }
            Self.exercise(Data(bytes))
        }
    }

    @Test(.timeLimit(.minutes(2)), arguments: names)
    func truncationsNeverTrapOrHang(name: String) throws {
        let original = try #require(Fixtures.all.first { $0.name == name }).data
        let database = try PalmDatabase(data: original)
        var lengths = Set<Int>([0, 1, 60, 68, 77, 78, 79])
        for index in 0..<database.recordCount {
            if let range = database.recordRange(index) {
                lengths.formUnion([range.lowerBound - 1, range.lowerBound, range.lowerBound + 1, range.lowerBound + 17])
            }
        }
        var rng = SplitMix64(seed: 99)
        for _ in 0..<40 { lengths.insert(Int.random(in: 0..<original.count, using: &rng)) }
        for length in lengths.sorted() where (0..<original.count).contains(length) {
            Self.exercise(original.prefix(length))
        }
    }

    /// Everything the library does with a book: open, count, convert (the first chapters
    /// and the last), the table of contents, the cover and a stylesheet.
    static func exercise(_ data: Data) {
        guard let book = try? MOBIBook(data: data, fallbackTitle: "") else { return }
        let count = book.chapterCount
        for index in 0..<min(count, 6) {
            if let chapter = try? book.chapter(at: index) {
                // Whatever comes out is still the model's shape.
                let units = chapter.text.utf16.count
                #expect(chapter.styleRuns.allSatisfy { $0.range.lowerBound >= 0 && $0.range.upperBound <= units })
                #expect(chapter.attachments.allSatisfy { (0..<units).contains($0.utf16Offset) })
            }
        }
        if count > 6 { _ = try? book.chapter(at: count - 1) }
        _ = try? book.chapter(at: count)
        for entry in book.toc {
            #expect(entry.chapterIndex >= 0 && entry.utf16Offset >= 0)
        }
        if let cover = book.metadata.coverResource { _ = try? book.resource(named: cover) }
        _ = try? book.resource(named: "flow:1")
        _ = try? book.resource(named: "image:999999")
    }

    static func mutate(_ bytes: inout [UInt8], records: [Range<Int>], using rng: inout SplitMix64) {
        guard !bytes.isEmpty else { return }
        // Where: anywhere, in the headers of record 0, near the start of some record (index
        // and table headers), or in the record list.
        func position() -> Int {
            switch Int.random(in: 0..<4, using: &rng) {
            case 0:
                return Int.random(in: 0..<bytes.count, using: &rng)
            case 1:
                let first = records.first ?? 0..<bytes.count
                return first.lowerBound + Int.random(in: 0..<max(1, min(first.count, 400)), using: &rng)
            case 2:
                let record = records.randomElement(using: &rng) ?? 0..<bytes.count
                return record.lowerBound + Int.random(in: 0..<max(1, min(record.count, 260)), using: &rng)
            default:
                return 76 + Int.random(in: 0..<max(1, 2 + 8 * records.count), using: &rng)
            }
        }
        let at = min(max(position(), 0), bytes.count - 1)
        switch Int.random(in: 0..<5, using: &rng) {
        case 0:
            bytes[at] = UInt8.random(in: 0...255, using: &rng)
        case 1:
            bytes[at] ^= UInt8(1 << Int.random(in: 0..<8, using: &rng))
        case 2:
            // A big-endian word set to an interesting value, aligned as header fields are.
            let aligned = at - at % 4
            let value = interesting.randomElement(using: &rng) ?? 0
            for offset in 0..<4 where aligned + offset < bytes.count {
                bytes[aligned + offset] = UInt8((value >> (24 - 8 * offset)) & 0xFF)
            }
        case 3:
            // A run zeroed.
            for offset in 0..<Int.random(in: 1...64, using: &rng) where at + offset < bytes.count {
                bytes[at + offset] = 0
            }
        default:
            // A run copied from elsewhere.
            let from = Int.random(in: 0..<bytes.count, using: &rng)
            for offset in 0..<Int.random(in: 1...64, using: &rng) where at + offset < bytes.count && from + offset < bytes.count {
                bytes[at + offset] = bytes[from + offset]
            }
        }
    }
}
