import AVFAudio
import Foundation
import ListeningContracts
import Testing
@testable import Playback

/// The on-device voice's speed as an utterance rate (design-2 §1.9): a measured table,
/// interpolated, clamped at its ends.
@Suite struct LocalSpeechRateTests {
    static let table = [
        LocalSpeechRate.Point(multiplier: 0.5, rate: 0.3),
        LocalSpeechRate.Point(multiplier: 1, rate: 0.5),
        LocalSpeechRate.Point(multiplier: 1.5, rate: 0.6),
        LocalSpeechRate.Point(multiplier: 2, rate: 0.7),
    ]

    @Test func theShippedTableIsMonotoneAndSpeaksTheDefaultRateAt1x() {
        #expect(LocalSpeechRate.isMonotone(LocalSpeechRate.table))
        #expect(LocalSpeechRate.table.count >= 2)
        #expect(abs(LocalSpeechRate.utteranceRate(for: 1) - AVSpeechUtteranceDefaultSpeechRate) < 0.005)
        #expect(LocalSpeechRate.table.allSatisfy {
            (AVSpeechUtteranceMinimumSpeechRate...AVSpeechUtteranceMaximumSpeechRate).contains($0.rate)
        })
        #expect(LocalSpeechRate.maxMultiplier == LocalSpeechRate.table.last?.multiplier)
        #expect(LocalSpeechRate.maxMultiplier >= 1.5)
    }

    /// CO1's measurement (simulator, super-compact zh-CN Tingting): 2x is rate 0.68, 1.5x
    /// about 0.59, and the voice cannot go below 0.556x (rate 0).
    @Test func theMeasuredCurve() {
        #expect(abs(LocalSpeechRate.utteranceRate(for: 2) - 0.68) < 0.005)
        #expect(abs(LocalSpeechRate.utteranceRate(for: 1.5) - 0.59) < 0.005)
        #expect(LocalSpeechRate.utteranceRate(for: 0.5) == 0)
        #expect(SystemVoiceProvider().maximumRate == 2)
    }

    @Test func pointsAreExactAndBetweenThemTheRateIsInterpolated() {
        for point in Self.table {
            #expect(LocalSpeechRate.utteranceRate(for: point.multiplier, in: Self.table) == point.rate)
        }
        #expect(abs(LocalSpeechRate.utteranceRate(for: 1.25, in: Self.table) - 0.55) < 1e-6)
        #expect(abs(LocalSpeechRate.utteranceRate(for: 0.75, in: Self.table) - 0.4) < 1e-6)
    }

    @Test func outsideTheTableTheEndsHold() {
        #expect(LocalSpeechRate.utteranceRate(for: 0.25, in: Self.table) == 0.3)
        #expect(LocalSpeechRate.utteranceRate(for: 3, in: Self.table) == 0.7)
        #expect(LocalSpeechRate.utteranceRate(for: .nan, in: Self.table) == AVSpeechUtteranceDefaultSpeechRate)
        #expect(LocalSpeechRate.utteranceRate(for: 1, in: []) == AVSpeechUtteranceDefaultSpeechRate)
    }

    @Test func monotoneMeansBothColumnsRise() {
        #expect(LocalSpeechRate.isMonotone(Self.table))
        #expect(!LocalSpeechRate.isMonotone(Self.table.reversed()))
        #expect(!LocalSpeechRate.isMonotone([Self.table[0], LocalSpeechRate.Point(multiplier: 0.9, rate: 0.29)]))
    }

    @Test func theProviderStopsAtTheTablesFastestSpeed() {
        #expect(SystemVoiceProvider().maximumRate == min(LocalSpeechRate.maxMultiplier, PlaybackRate.range.upperBound))
    }

    #if DEBUG
    @Test func speechSecondsLeaveTheSilenceAtBothEndsOut() {
        let samples = [Float](repeating: 0, count: 2_400) + [Float](repeating: 0.2, count: 24_000)
            + [Float](repeating: 0, count: 4_800)
        #expect(abs(LocalSpeechRate.speechSeconds(of: samples) - 1) < 1e-9)
        #expect(LocalSpeechRate.speechSeconds(of: [0, 0, 0]) == 0)
    }

    /// The measurement itself, with a real zh-CN voice where one is installed: faster rates
    /// speak the sentence in less time. (The table's numbers come from the simulator run of
    /// `-HBMeasureLocalRates`; a Mac voice differs.)
    @Test(.enabled(if: AVSpeechSynthesisVoice.speechVoices().contains { $0.language == "zh-CN" }, "no zh-CN voice"))
    func measuringARealVoiceGivesFasterRatesShorterSpeech() async throws {
        let voice = try #require(AVSpeechSynthesisVoice.speechVoices().first { $0.language == "zh-CN" })
        let measured = try await LocalSpeechRate.measure(voiceID: voice.identifier, rates: [0.4, 0.5, 0.6])
        #expect(measured.map(\.rate) == [0.4, 0.5, 0.6])
        #expect(measured.first { $0.rate == 0.5 }.map { abs(($0.multiplier ?? 0) - 1) < 1e-9 } == true)
        #expect(measured[0].speechSeconds > measured[1].speechSeconds)
        #expect(measured[1].speechSeconds > measured[2].speechSeconds)
    }
    #endif
}
