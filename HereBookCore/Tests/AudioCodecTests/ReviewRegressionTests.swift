import Foundation
import ListeningContracts
import Testing
import TTSPlanning
@testable import AudioCodec

/// Defects found in review, kept as regression tests. Each test states the behavior the
/// module promises and failed while the defect was there.

/// A 200 that stops being decodable part-way through (four undecodable frames in a row):
/// at a clean end it is the provider's error (decision 81: `.undecodable`), after a broken
/// transfer nothing of it is kept. Either way it is never stored, so it is never timed.
@Suite struct DecodeErrorInAWholeResponseTests {
    static func damaged(_ data: Data, frames: Range<Int>) -> Data {
        var bytes = data
        for frame in frames {
            let start = frame * Fixture.frameLength
            bytes.replaceSubrange((start + 4)..<(start + Fixture.frameLength), with: Data(repeating: 0xFF, count: Fixture.frameLength - 4))
        }
        return bytes
    }

    @Test func theAnalysisReturnsOnlyOnceTheBytesHaveEnded() async throws {
        // PieceAnalyzer's documentation: "returns once the bytes have ended".
        let bytes = GrowingBytes(Self.damaged(Fixture.mp3, frames: 100..<104))
        let analysis = Task { try await PieceAnalyzer(bytes: bytes, sentences: alignmentSentences(for: Fixture.text)).analyze() }
        #expect(await eventually { await bytes.waitingReaders == 1 }, "the analysis returned while the response was still arriving")
        await bytes.end()
        let audio = try await analysis.value
        guard case .decoderFailed = audio.decodeError else {
            Issue.record("expected a decode error, got \(String(describing: audio.decodeError))")
            return
        }
        // Every byte was read once: what came after the error was passed over, not left.
        #expect(await bytes.bytesRead == Fixture.mp3.count)
    }
}
