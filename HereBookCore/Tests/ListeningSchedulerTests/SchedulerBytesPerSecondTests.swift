import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
@testable import ListeningScheduler

// design-2 §7.6: bytes per second follow the config's output format: the provisional offsets
// of an arriving response are refreshed after one second of its audio, and the store's check
// is as large as the largest piece the config may buy.

private let chapterZero = ChapterKey(bookID: TestBook.id, chapterIndex: 0)

private enum Formats {
    static let dataSaver = "audio-16khz-32kbitrate-mono-mp3"
    static let standard = AzureVoiceConfig.defaultOutputFormat
    static let high = "audio-24khz-96kbitrate-mono-mp3"
}

private func config(format: String, requestSize: Int = 1000) -> SchedulerConfig {
    SchedulerConfig(
        id: "a", azure: AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural", outputFormat: format),
        tier: .f0, requestSize: requestSize, keyFingerprint: "fp-a")
}

@Suite struct SchedulerBytesPerSecondTests {
    @Test func theRateFollowsTheFormat() {
        #expect(SchedulerTuning.bytesPerSecond(of: AzureVoiceConfig(region: "westus", voice: "v", outputFormat: Formats.standard)) == 6000)
        #expect(SchedulerTuning.bytesPerSecond(of: AzureVoiceConfig(region: "westus", voice: "v", outputFormat: Formats.high)) == 12_000)
        #expect(SchedulerTuning.bytesPerSecond(of: AzureVoiceConfig(region: "westus", voice: "v", outputFormat: Formats.dataSaver)) == 4000)
        // A name it cannot read: the 48 kbit/s figure.
        #expect(SchedulerTuning.bytesPerSecond(of: AzureVoiceConfig(region: "westus", voice: "v", outputFormat: "riff-24khz-16bit-mono-pcm")) == 6000)
    }

    /// Offsets are refreshed after one second of the format's audio.
    @Test(arguments: [(Formats.dataSaver, 3_000, 5_000), (Formats.standard, 5_000, 7_000), (Formats.high, 11_000, 13_000)])
    func theOffsetsAreRefreshedAfterOneSecondOfAudio(format: String, below: Int, above: Int) async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([config(format: format)])
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        await harness.answer(0, with: [.responseStarted(ResponseHead(status: 200, contentType: "audio/mpeg")),
                                       .bytes(Fixture.audio.prefix(below))])
        let early = try #require(await harness.scheduler.chapterAudio(for: chapterZero)?.arriving.first)
        #expect(early.provisionalOffsets == nil)
        await harness.answer(0, with: [.bytes(Fixture.audio.dropFirst(below).prefix(above - below))])
        let later = try #require(await harness.scheduler.chapterAudio(for: chapterZero)?.arriving.first)
        #expect(later.provisionalOffsets != nil)
    }

    /// The store's check writes what the largest piece takes: 1,000 characters at 0.2 s
    /// each is 200 s of audio.
    @Test func theStoreCheckIsAsLargeAsTheLargestPiece() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let scheduler = harness.scheduler
        for (format, bytes) in [(Formats.dataSaver, 800_000), (Formats.standard, 1_200_000), (Formats.high, 2_400_000)] {
            await harness.start([config(format: format)])
            let usable = try #require(await scheduler.roster.usable.first)
            #expect(await scheduler.storeProbeBytes(for: usable) == bytes)
        }
        // At 2× the pace halves, and so does the check.
        await harness.listen(.paused, at: 0, rate: 2)
        let fast = try #require(await scheduler.roster.usable.first)
        #expect(await scheduler.storeProbeBytes(for: fast) == 1_200_000)
    }
}
