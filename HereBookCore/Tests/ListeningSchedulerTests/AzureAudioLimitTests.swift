import CoreModel
import Foundation
import ListeningTestSupport
import Testing
import TTSConfig
@testable import ListeningScheduler

/// Azure's limit is 10 minutes of audio per request, not characters (decision 96): the
/// Later Requests setting goes to 2,000, and a request is kept under 8 minutes of expected
/// audio at the voice's speed.
@Suite struct AzureAudioLimitTests {
    static func config(size: Int, voice: CloudVoiceConfig? = nil) -> SchedulerConfig {
        SchedulerConfig(
            id: "a", voice: voice ?? .azure(AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural")),
            tier: .f0, requestSize: size, keyFingerprint: "fp-a")
    }

    @Test func theSettingGoesToTwoThousand() {
        #expect(Self.config(size: 5_000).requestSize == 2_000)
        #expect(RequestSize.range == 50...2_000)
    }

    @Test func slowSpeedsKeepARequestUnderEightMinutes() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let config = Self.config(size: 2_000)
        let atOne = try #require(ConfigRoster([config], synthesisRate: 1).usable.first)
        let atHalf = try #require(ConfigRoster([config], synthesisRate: 0.5).usable.first)
        let atTwo = try #require(ConfigRoster([config], synthesisRate: 2).usable.first)
        // The seed's 0.2 s a character: 480 s ÷ 0.2 = 2,400 at 1×, 1,200 at 0.5×.
        #expect(await harness.scheduler.requestSize(of: atOne) == 2_000)
        #expect(await harness.scheduler.requestSize(of: atHalf) == 1_200)
        #expect(await harness.scheduler.requestSize(of: atTwo) == 2_000)
    }

    @Test func anOpenAICompatibleServerHasNoSuchLimit() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let server = OpenAICompatibleVoiceConfig(baseURL: "http://h:8000/v1", model: "m", voice: "v")
        let config = Self.config(size: 4_096, voice: .openAICompatible(server))
        let atHalf = try #require(ConfigRoster([config], synthesisRate: 0.5).usable.first)
        #expect(config.requestSize == 4_096)
        #expect(await harness.scheduler.requestSize(of: atHalf) == 4_096)
    }
}
