import CoreModel
import Foundation
import Testing
import TTSConfig
@testable import ListeningScheduler

@Suite struct SchedulerConfigTests {
    @Test func fixturesDirectoryIsBundled() {
        #expect(Bundle.module.url(forResource: "Fixtures", withExtension: nil) != nil)
    }

    @Test func theRequestSizeIsTheUsersElseTheConfigsWithinItsRange() {
        let azure = AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural", maxRequestCharacters: 700)
        #expect(SchedulerConfig(id: "a", azure: azure, keyFingerprint: "f").requestSize == 700)
        #expect(SchedulerConfig(id: "a", azure: azure, requestSize: 120, keyFingerprint: "f").requestSize == 120)
        #expect(SchedulerConfig(id: "a", azure: azure, requestSize: 5_000, keyFingerprint: "f").requestSize == 2_000)
        #expect(SchedulerConfig(id: "a", azure: nil, keyFingerprint: nil).requestSize == RequestSize.defaultCharacters)
        #expect(SchedulerConfig(id: "a", azure: azure, requestsPerMinute: 0, keyFingerprint: "f").requestsPerMinute == 1)
    }
}
