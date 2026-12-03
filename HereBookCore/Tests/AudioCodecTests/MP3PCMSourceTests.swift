import Foundation
import ListeningContracts
import Testing
@testable import AudioCodec

/// The decoder as the renderer sees it: a `PCMSource` over a `PieceByteSource`.
@Suite struct MP3PCMSourceTests {
    @Test func aStoredPieceIsDecodedFromItsStart() async throws {
        let source = MP3PCMSource(bytes: GrowingBytes(Fixture.mp3, ended: true))
        let audio = try await drain(source, maxSamples: 4_800)
        #expect(audio.startSample == 0)
        #expect(audio.samples == Fixture.reference)
        // Over stays over.
        #expect(try await source.next(maxSamples: 4_800) == nil)
        #expect(try await source.next(maxSamples: 4_800) == nil)
    }

    @Test(arguments: [1, 577, 100_000])
    func chunksAreAsLargeAsAskedOrSmaller(maxSamples: Int) async throws {
        let source = MP3PCMSource(bytes: GrowingBytes(Fixture.mp3.prefix(144 * 60), ended: true))
        // `drain` checks every chunk against `maxSamples` and for gaps.
        let audio = try await drain(source, maxSamples: maxSamples)
        #expect(audio.samples.count == 60 * Fixture.samplesPerFrame)
    }

    @Test(arguments: [720, 6_480, 32_768])
    func aResponseIsDecodedWhileItArrives(blockSize: Int) async throws {
        let bytes = GrowingBytes()
        let source = MP3PCMSource(bytes: bytes)
        let pulling = Task { try await drain(source) }
        var offset = 0
        while offset < Fixture.mp3.count {
            let end = min(Fixture.mp3.count, offset + blockSize)
            await bytes.append(Fixture.mp3.subdata(in: offset..<end))
            offset = end
            await Task.yield()
        }
        await bytes.end()
        #expect(try await pulling.value.samples == Fixture.reference)
    }

    @Test func aPieceThatWasRemovedFailsThePull() async throws {
        let bytes = GrowingBytes(Fixture.mp3.prefix(14_400))
        let source = MP3PCMSource(bytes: bytes)
        #expect(try await source.next(maxSamples: 1_000) != nil)
        await bytes.remove()
        await #expect(throws: PieceReadError.removed) {
            while try await source.next(maxSamples: 24_000) != nil {}
        }
    }

    @Test func bytesThatAreNotAudioFailThePull() async throws {
        let source = MP3PCMSource(bytes: GrowingBytes(noise(count: 3_000), ended: true))
        await #expect(throws: MP3DecodeError.notMP3) { try await source.next(maxSamples: 24_000) }
        let seeking = MP3PCMSource(bytes: GrowingBytes(noise(count: 3_000), ended: true), startSample: 48_000)
        await #expect(throws: MP3DecodeError.notMP3) { try await seeking.next(maxSamples: 24_000) }
    }

    @Test func itReadsNoFurtherThanItWasAskedToPlay() async throws {
        let bytes = GrowingBytes(Fixture.mp3, ended: true)
        let source = MP3PCMSource(bytes: bytes)
        for _ in 0..<10 { _ = try await source.next(maxSamples: 480) }
        // 0.2 s were handed out; one read of 0.72 s is all it took.
        #expect(await bytes.bytesRead == MP3PCMSource.readLength)
    }

    // MARK: - Starting in the middle

    @Test(arguments: [1, 575, 576, 577, 5_760, 5_761, 100_000, 240_000, 388_223])
    func aStartInTheMiddleGivesTheSameSamplesAsADecodeFromTheStart(startSample: Int) async throws {
        let source = MP3PCMSource(bytes: GrowingBytes(Fixture.mp3, ended: true), startSample: startSample)
        let audio = try await drain(source)
        #expect(audio.startSample == startSample)
        // The last 1,105 samples of a stream lean on its final frame alone; everything in
        // front of them must be bit for bit what the decode from the start gave.
        #expect(audio.samples == Array(Fixture.reference[startSample...]))
    }

    @Test func everyFrameBoundaryIsAnExactStart() async throws {
        let bytes = GrowingBytes(Fixture.mp3, ended: true)
        for frame in stride(from: 1, to: Fixture.frameCount, by: 5) {
            let start = frame * Fixture.samplesPerFrame
            let source = MP3PCMSource(bytes: bytes, startSample: start)
            let chunk = try #require(try await source.next(maxSamples: 2_000))
            #expect(chunk.startSample == start)
            #expect(chunk.samples == Array(Fixture.reference[start..<(start + chunk.samples.count)]), "frame \(frame)")
        }
    }

    @Test func aStartInTheMiddleDoesNotReadWhatLiesBefore() async throws {
        let bytes = GrowingBytes(Fixture.mp3, ended: true)
        let start = 600 * Fixture.samplesPerFrame
        let source = MP3PCMSource(bytes: bytes, startSample: start)
        let chunk = try #require(try await source.next(maxSamples: 1_000))
        #expect(chunk.samples == Array(Fixture.reference[start..<(start + 1_000)]))
        // The first frames (to learn the format), three headers at the target, one block.
        #expect(await bytes.bytesRead < 3 * MP3PCMSource.readLength)
    }

    @Test func aStartPastTheEndIsOverAtOnce() async throws {
        let source = MP3PCMSource(bytes: GrowingBytes(Fixture.mp3, ended: true), startSample: Fixture.reference.count + 10)
        #expect(try await source.next(maxSamples: 1_000) == nil)
    }

    @Test func framesThatAreNotWhereArithmeticPutsThemAreFoundByReading() async throws {
        // 200 stray bytes after frame 300: every later frame is 200 bytes further on than
        // its index says. Where arithmetic expects frame 490 the stream is in the middle
        // of frame 488, and the next boundary after that is frame 489, not 490.
        let cut = 300 * Fixture.frameLength
        let broken = Data(Fixture.mp3.prefix(cut) + noise(count: 200) + Fixture.mp3.suffix(from: cut))
        let expected = try streamDecode(broken, blockSize: 4_096)
        let start = 500 * Fixture.samplesPerFrame + 3
        let source = MP3PCMSource(bytes: GrowingBytes(broken, ended: true), startSample: start)
        #expect(try await drain(source).samples == Array(expected[start...]))
    }

    @Test func aResampledStreamStartsInTheMiddleOnTheSameTimeline() async throws {
        let whole = try streamDecode(SixteenKilohertz.mp3, blockSize: 4_096)
        let start = 200_001
        let source = MP3PCMSource(bytes: GrowingBytes(SixteenKilohertz.mp3, ended: true), startSample: start)
        let audio = try await drain(source)
        #expect(audio.startSample == start)
        #expect(audio.samples.count == whole.count - start)
        #expect(zip(audio.samples, whole[start...]).allSatisfy { abs($0 - $1) < 1e-4 })
    }
}
