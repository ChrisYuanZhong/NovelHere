import Foundation
import ListeningContracts
import Testing

@Suite struct InMemoryPCMSourceTests {
    static func ramp(_ count: Int) -> [Float] { (0..<count).map { Float($0) } }

    @Test func chunksFollowEachOtherAndEndWithNil() async throws {
        let source = InMemoryPCMSource(PCMChunk(startSample: 4_800, samples: Self.ramp(2_500)))
        var chunks: [PCMChunk] = []
        while let chunk = try await source.next(maxSamples: 1_024) { chunks.append(chunk) }
        #expect(chunks.map(\.samples.count) == [1_024, 1_024, 452])
        #expect(chunks.first?.startSample == 4_800)
        for (earlier, later) in zip(chunks, chunks.dropFirst()) {
            #expect(earlier.endSample == later.startSample)
        }
        #expect(chunks.flatMap(\.samples) == Self.ramp(2_500))
        // Over means over.
        #expect(try await source.next(maxSamples: 1_024) == nil)
        #expect(try await source.next(maxSamples: 1) == nil)
    }

    @Test func aChunkIsNeverEmpty() async throws {
        let source = InMemoryPCMSource(PCMChunk(samples: Self.ramp(3)))
        #expect(try await source.next(maxSamples: 0)?.samples == [0])
        #expect(try await source.next(maxSamples: -7)?.samples == [1])
        #expect(try await source.next(maxSamples: 100)?.samples == [2])
        #expect(try await source.next(maxSamples: 100) == nil)
        #expect(try await InMemoryPCMSource(PCMChunk(samples: [])).next(maxSamples: 10) == nil)
    }

    @Test func aCancelledPullThrows() async {
        let source = InMemoryPCMSource(PCMChunk(samples: Self.ramp(10)))
        let pull = Task {
            await Task.yield()
            try Task.checkCancellation()
            return try await source.next(maxSamples: 4)
        }
        pull.cancel()
        await #expect(throws: CancellationError.self) { try await pull.value }
    }

    @Test func renderItemPlaysASourceAsItIsByDefault() {
        let item = RenderItem(source: InMemoryPCMSource(PCMChunk(samples: Self.ramp(10))))
        #expect(item.endSample == nil)
        #expect(item.fadeInSamples == 0)
        #expect(item.gain == 1)
        #expect(item.id != RenderItem(source: item.source).id)
        #expect(RenderPosition(item: item.id, sample: 36_000).seconds == 1.5)
    }
}
