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

    @Test func itWaitsForBytesInsteadOfInventingAudio() async throws {
        let bytes = GrowingBytes()
        let source = MP3PCMSource(bytes: bytes)
        let first = Task { try await source.next(maxSamples: 24_000) }
        #expect(await eventually { await bytes.waitingReaders == 1 })

        // Ten frames: the decoder keeps 529 samples back until it sees what follows.
        await bytes.append(Fixture.mp3.prefix(1_440))
        let chunk = try #require(try await first.value)
        #expect(chunk.startSample == 0)
        #expect(chunk.samples == Array(Fixture.reference[..<(5_760 - 529)]))

        // Nothing more yet: the next pull waits again, and the end of the bytes ends it.
        let second = Task { try await source.next(maxSamples: 24_000) }
        #expect(await eventually { await bytes.waitingReaders == 1 })
        await bytes.end()
        let tail = try #require(try await second.value)
        #expect(tail.startSample == 5_760 - 529)
        #expect(tail.samples.count == 529)
        #expect(try await source.next(maxSamples: 24_000) == nil)
    }

    @Test func cancellingThePullEndsTheWaitForBytes() async throws {
        let bytes = GrowingBytes()
        let source = MP3PCMSource(bytes: bytes)
        let pulling = Task { try await source.next(maxSamples: 24_000) }
        #expect(await eventually { await bytes.waitingReaders == 1 })
        pulling.cancel()
        await #expect(throws: CancellationError.self) { try await pulling.value }
        // A source that threw is finished.
        await bytes.append(Fixture.mp3)
        #expect(try await source.next(maxSamples: 24_000) == nil)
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

    @Test func aStartInAResponseThatHasNotReachedItWaits() async throws {
        let bytes = GrowingBytes(Fixture.mp3.prefix(1_440))
        let start = 300 * Fixture.samplesPerFrame + 17
        let source = MP3PCMSource(bytes: bytes, startSample: start)
        let pulling = Task { try await drain(source) }
        #expect(await eventually { await bytes.waitingReaders == 1 })
        await bytes.append(Fixture.mp3.suffix(from: 1_440))
        await bytes.end()
        let audio = try await pulling.value
        #expect(audio.startSample == start)
        #expect(audio.samples == Array(Fixture.reference[start...]))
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
