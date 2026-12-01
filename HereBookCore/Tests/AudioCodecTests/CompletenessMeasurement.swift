import Foundation
import ListeningContracts
import Testing
import TTSPlanning
@testable import AudioCodec

/// Where `AnalyzedAudio.minimumTrailingSilenceSeconds` comes from: the trailing silence of
/// the responses of spike a, whole and cut at many places (docs/spikes/streaming-decode.md,
/// "Is the response whole?"). Opt-in: `HB_COMPLETENESS_REPORT=1`; a cut every
/// `HB_COMPLETENESS_STRIDE` frames (default 7). Prints figures and checks only what the
/// threshold must satisfy.
@Suite(.enabled(
    if: SpikeAudio.isAvailable && ProcessInfo.processInfo.environment["HB_COMPLETENESS_REPORT"] != nil,
    "HB_COMPLETENESS_REPORT is not set or the spike audio is not on this machine"))
struct CompletenessMeasurement {
    static let thresholds: [TimeInterval] = [0.30, 0.40, 0.45, 0.50, 0.55, 0.58, 0.60]

    @Test(arguments: SpikeAudio.names)
    func wholeResponse(name: String) async throws {
        let mp3 = try SpikeAudio.mp3(name)
        let audio = try await PieceAnalyzer.analyze(bytes: GrowingBytes(mp3, ended: true), sentences: [])
        let interior = audio.silences.filter { $0.startSample > 0 && $0.endSample < audio.sampleCount }.map(\.duration)
        print(String(
            format: "whole %@: %.3f s, lead %.3f s, trailing %.3f s, longest interior silence %.3f s, verdict %@",
            name, audio.duration, audio.leadSilence, audio.trailingSilence, interior.max() ?? 0, "\(audio.verdict(speed: 1))"))
    }

    @Test(arguments: SpikeAudioAlignmentReport.spoken)
    func cutResponses(name: String) async throws {
        let mp3 = try SpikeAudio.mp3(name)
        let frameLength = 144
        let stride = Int(ProcessInfo.processInfo.environment["HB_COMPLETENESS_STRIDE"] ?? "") ?? 7
        let frames = mp3.count / frameLength
        var trailing: [TimeInterval] = []
        // Cut after every `stride` frames, at a frame boundary and in the middle of the
        // next frame (which the framer drops), up to the last frame before the end.
        for frame in Swift.stride(from: 5, to: frames - 1, by: stride) {
            for extra in [0, frameLength / 2] {
                let audio = try await PieceAnalyzer.analyze(
                    bytes: GrowingBytes(mp3.prefix(frame * frameLength + extra), ended: true), sentences: [])
                #expect(audio.decodeError == nil)
                trailing.append(audio.decodeError == nil ? audio.trailingSilence : 0)
            }
        }
        let counts = Self.thresholds.map { threshold in trailing.count { $0 >= threshold } }
        let share = zip(Self.thresholds, counts).map { String(format: "%.2f: %d (%.1f%%)", $0, $1, 100 * Double($1) / Double(trailing.count)) }
        let tenths = trailing.map { min(Int(($0 * 10).rounded(.down)), 10) }
        let histogram = (0...10).map { bin in "\(bin): \(tenths.count { $0 == bin })" }
        print("cuts \(name): \(trailing.count) cuts; ending in a silence of at least " + share.joined(separator: ", "))
        print("cuts \(name): trailing silence in tenths of a second (10: 1 s or more): " + histogram.joined(separator: ", "))
    }
}
