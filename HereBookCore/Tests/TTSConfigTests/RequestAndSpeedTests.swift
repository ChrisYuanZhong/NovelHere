import CoreModel
import Foundation
import Testing
@testable import TTSConfig

@Suite struct AzureRequestBuilderTests {
    @Test func synthesisRequest() throws {
        let azure = try #require(try TTSConfigImporter.importConfigs(from: Fixture.sampleData()).first?.azure)
        let request = try AzureRequestBuilder.makeRequest(text: "你好 & 再见", config: azure, secret: Fixture.fakeKey)
        #expect(request.url?.absoluteString == "https://westus.tts.speech.microsoft.com/cognitiveservices/v1")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Ocp-Apim-Subscription-Key") == Fixture.fakeKey)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/ssml+xml")
        #expect(request.value(forHTTPHeaderField: "X-Microsoft-OutputFormat") == "audio-24khz-48kbitrate-mono-mp3")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "AiyueTTS")
        #expect(request.allHTTPHeaderFields?.count == 4)
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(body == SSMLBuilder().ssml(for: "你好 & 再见", config: azure))
        #expect(body.contains(">你好 &amp; 再见</voice>"))
    }

    @Test func theConfigsVoiceAndTheDefaultUserAgent() throws {
        let request = try AzureRequestBuilder.makeRequest(
            text: "Hi", config: plainConfig(voice: "en-US-AvaNeural"), secret: "  key-with-spaces \n")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "HereBook")
        #expect(request.value(forHTTPHeaderField: "Ocp-Apim-Subscription-Key") == "key-with-spaces")
        #expect(String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("name=\"en-US-AvaNeural\""))
    }

    @Test func voicesListRequest() throws {
        let request = try AzureRequestBuilder.voicesListRequest(config: plainConfig(), secret: "k")
        #expect(request.url?.absoluteString == "https://westus.tts.speech.microsoft.com/cognitiveservices/voices/list")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Ocp-Apim-Subscription-Key") == "k")
        #expect(request.httpBody == nil)

        let china = AzureVoiceConfig(host: "chinaeast2.tts.speech.azure.cn", region: "chinaeast2", voice: "zh-CN-XiaoxiaoNeural")
        #expect(try AzureRequestBuilder.voicesListRequest(config: china, secret: "k").url?.absoluteString
            == "https://chinaeast2.tts.speech.azure.cn/cognitiveservices/voices/list")
    }

    @Test(arguments: ["example.com", "westus.tts.speech.microsoft.com.example.com", "", "westus.tts.speech.microsoft.com/x@example.com"])
    func theKeyIsNeverSentToAnotherHost(host: String) {
        var config = plainConfig()
        config.host = host
        #expect(throws: AzureRequestError.invalidHost) {
            try AzureRequestBuilder.makeRequest(text: "你好", config: config, secret: "k")
        }
        #expect(throws: AzureRequestError.invalidHost) {
            try AzureRequestBuilder.voicesListRequest(config: config, secret: "k")
        }
    }

    @Test func rejectsUnusableSecretsAndEmptyText() {
        #expect(throws: AzureRequestError.invalidSecret) {
            try AzureRequestBuilder.makeRequest(text: "你好", config: plainConfig(), secret: "  ")
        }
        #expect(throws: AzureRequestError.invalidSecret) {
            try AzureRequestBuilder.makeRequest(text: "你好", config: plainConfig(), secret: "key\r\nX-Injected: 1")
        }
        #expect(throws: AzureRequestError.noSpeakableContent) {
            try AzureRequestBuilder.makeRequest(text: "……！\n", config: plainConfig(), secret: "k")
        }
    }

    @Test func headerValuesFromAFileCannotAddHeaders() throws {
        var config = plainConfig()
        config.userAgent = "Agent\r\nX-Injected: 1"
        config.outputFormat = "audio-24khz-48kbitrate-mono-mp3\n"
        let request = try AzureRequestBuilder.makeRequest(text: "你好", config: config, secret: "k")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "AgentX-Injected: 1")
        #expect(request.value(forHTTPHeaderField: "X-Microsoft-OutputFormat") == "audio-24khz-48kbitrate-mono-mp3")
        #expect(request.value(forHTTPHeaderField: "X-Injected") == nil)
    }
}

@Suite struct AzureVoiceConfigTests {
    @Test func fingerprintHasNoKeyRegionOrHost() throws {
        let azure = try #require(try TTSConfigImporter.importConfigs(from: Fixture.sampleData()).first?.azure)
        #expect(azure.fingerprint == VoiceFingerprint(
            serviceFamily: "azure", voice: "zh-CN-XiaoxiaoMultilingualNeural",
            outputFormat: "audio-24khz-48kbitrate-mono-mp3"))
        #expect(azure.fingerprint.stableString
            == "family=azure;voice=zh-CN-XiaoxiaoMultilingualNeural;format=audio-24khz-48kbitrate-mono-mp3")

        var moved = azure
        moved.host = "chinaeast2.tts.speech.azure.cn"
        moved.region = "chinaeast2"
        moved.userAgent = "Other"
        moved.maxRequestCharacters = 300
        moved.legacyRatePercent = nil
        moved.limits.requestsPerMinute = 200
        #expect(moved.fingerprint == azure.fingerprint)
        #expect(!azure.fingerprint.stableString.contains("westus"))
        #expect(!azure.fingerprint.stableString.contains(Fixture.fakeKey))
    }

    @Test func fingerprintFollowsWhatChangesTheAudio() {
        let base = plainConfig()
        var changed = base
        changed.voice = "zh-CN-YunxiNeural"
        #expect(changed.fingerprint != base.fingerprint)
        changed = base; changed.outputFormat = "audio-48khz-96kbitrate-mono-mp3"
        #expect(changed.fingerprint != base.fingerprint)
        changed = base; changed.pitch = "+5%"
        #expect(changed.fingerprint.pitch == "+5%")
        changed = base; changed.serverRate = "+10%"
        #expect(changed.fingerprint.serverRate == "+10%")
        changed = base; changed.style = "chat"
        #expect(changed.fingerprint.style == "chat")
        var degree = changed; degree.styleDegree = "2"
        #expect(degree.fingerprint != changed.fingerprint)
        var role = changed; role.role = "Girl"
        #expect(role.fingerprint.style == "chat|role=Girl")
        #expect(styledConfig().fingerprint.style == "cheerful|degree=2|role=Girl")
        var ava = base
        ava.voice = "en-US-AvaNeural"
        #expect(ava.fingerprint.voice == "en-US-AvaNeural")
    }

    /// design-2 §1.3: the speaking language is folded into the style field, after style,
    /// degree and role, so `VoiceFingerprint` gains no field and nothing without it changes.
    @Test func theSpeakingLanguageFoldsIntoTheStyle() {
        let base = plainConfig(voice: "zh-CN-XiaoxiaoMultilingualNeural")
        var language = base
        language.speakingLanguage = "zh-CN"
        #expect(language.fingerprint.style == "lang=zh-CN")
        #expect(language.fingerprint != base.fingerprint)
        #expect(base.fingerprint.style == nil)
        var styled = styledConfig()
        let before = styled.fingerprint
        styled.speakingLanguage = "en-US"
        #expect(styled.fingerprint.style == "cheerful|degree=2|role=Girl|lang=en-US")
        styled.speakingLanguage = nil
        #expect(styled.fingerprint == before)
        // The stable string's format is the same; only the style text grew (escaped as
        // every style is).
        #expect(language.fingerprint.stableString.contains(";style=lang%3Dzh-CN;"))
        #expect(AzureVoiceConfig(region: "westus", voice: "v", speakingLanguage: "  ").speakingLanguage == nil)
    }

    /// design-2 §1.1: Fixed Speed is a `:` in the name, and such a voice's audio is tagged
    /// with what is sent: no pitch, no rate.
    @Test func fixedSpeedVoices() {
        for name in ["zh-CN-Bo:MAI-Voice-2", "zh-CN-Bo:MAI-Voice-2.1-Flash", "zh-CN-Xiaoqi:DragonLatestNeural", "en-US-Ava:DragonHDLatestNeural"] {
            var config = plainConfig(voice: name)
            #expect(!config.supportsProsody)
            config.serverRate = "1.50"
            config.pitch = "+5%"
            #expect(config.fingerprint.serverRate == nil)
            #expect(config.fingerprint.pitch == nil)
        }
        for name in ["zh-CN-XiaoxiaoMultilingualNeural", "en-US-AvaNeural", "custom"] {
            #expect(plainConfig(voice: name).supportsProsody)
        }
        var neural = plainConfig()
        neural.serverRate = "1.50"
        #expect(neural.fingerprint.serverRate == "1.50")
        var fixed = neural
        fixed.voice = "zh-CN-Bo:MAI-Voice-2"
        #expect(fixed.fingerprint.serverRate == nil)
    }

    @Test func initializerNormalizes() {
        let config = AzureVoiceConfig(
            region: " WestUS ", voice: " zh-CN-XiaoxiaoNeural ", style: " ", pitch: "", outputFormat: " ",
            maxRequestCharacters: 5000)
        #expect(config.region == "westus")
        #expect(config.host == "westus.tts.speech.microsoft.com")
        #expect(config.voice == "zh-CN-XiaoxiaoNeural")
        #expect(config.style == nil && config.pitch == nil)
        #expect(config.outputFormat == AzureVoiceConfig.defaultOutputFormat)
        #expect(config.maxRequestCharacters == 1000)
        #expect(AzureVoiceConfig(region: "westus", voice: "v", maxRequestCharacters: 1).maxRequestCharacters == 50)
        #expect(AzureVoiceConfig(region: "westus", voice: "v").maxRequestCharacters == RequestSize.defaultCharacters)
        #expect(config.limits.requestsPerMinute == 20 && config.limits.monthlyAllowance == 500_000)
    }

    @Test func hostParsing() {
        #expect(AzureVoiceConfig.region(fromHost: "westus.tts.speech.microsoft.com") == "westus")
        #expect(AzureVoiceConfig.region(fromHost: "ChinaEast2.TTS.speech.azure.cn") == "chinaeast2")
        #expect(AzureVoiceConfig.region(fromHost: "tts.speech.microsoft.com") == nil)
        #expect(AzureVoiceConfig.region(fromHost: ".tts.speech.microsoft.com") == nil)
        #expect(AzureVoiceConfig.region(fromHost: "a.b.tts.speech.microsoft.com") == nil)
        #expect(AzureVoiceConfig.region(fromHost: "evil.com/x.tts.speech.microsoft.com") == nil)
        #expect(AzureVoiceConfig.region(fromHost: "westus.tts.speech.microsoft.com.evil.com") == nil)
        #expect(AzureVoiceConfig.host(forRegion: "EastAsia") == "eastasia.tts.speech.microsoft.com")
        #expect(AzureVoiceConfig.language(fromVoice: "zh-CN-shaanxi-XiaoniNeural") == "zh-CN-shaanxi")
    }

    @Test func codableRoundTrip() throws {
        var config = styledConfig()
        config.voiceChoices = [.init(name: "a", display: "A")]
        config.legacyRatePercent = 0.66
        config.speakingLanguage = "zh-CN"
        let data = try JSONEncoder().encode(config)
        #expect(try JSONDecoder().decode(AzureVoiceConfig.self, from: data) == config)
        // Written before the speaking language existed: read as Automatic.
        var old = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        old["speakingLanguage"] = nil
        let decoded = try JSONDecoder().decode(
            AzureVoiceConfig.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(decoded.speakingLanguage == nil)
        #expect(decoded.style == config.style)
    }
}

@Suite struct SpeedMappingTests {
    @Test func anchors() {
        #expect(SpeedMapping.multiplier(forLegacyRatePercent: 0) == 0.5)
        #expect(SpeedMapping.multiplier(forLegacyRatePercent: 0.5) == 1.0)
        #expect(SpeedMapping.multiplier(forLegacyRatePercent: 1) == 2.0)
        #expect(abs(SpeedMapping.multiplier(forLegacyRatePercent: 0.25) - 0.70710678) < 1e-6)
        #expect(abs(SpeedMapping.multiplier(forLegacyRatePercent: 0.75) - 1.41421356) < 1e-6)
    }

    @Test func theOwnersSliderValue() {
        // 0.5 * 4^0.66 = 1.2483...
        #expect(abs(SpeedMapping.multiplier(forLegacyRatePercent: 0.6600000262260437) - 1.2483) < 1e-3)
    }

    @Test func clampsAndSurvivesNonsense() {
        #expect(SpeedMapping.multiplier(forLegacyRatePercent: -3) == 0.5)
        #expect(SpeedMapping.multiplier(forLegacyRatePercent: 7) == 2.0)
        #expect(SpeedMapping.multiplier(forLegacyRatePercent: .nan) == 1.0)
        #expect(SpeedMapping.multiplier(forLegacyRatePercent: .infinity) == 1.0)
    }

    @Test func newConfigsStartAtNormalSpeed() throws {
        #expect(SpeedMapping.defaultMultiplier == 1.0)
        // The imported value is kept for the optional "keep original speed" choice only.
        let azure = try #require(try TTSConfigImporter.importConfigs(from: Fixture.sampleData()).first?.azure)
        #expect(azure.legacyRatePercent != nil)
        #expect(azure.serverRate == nil)
    }

    @Test func inverse() {
        for p in stride(from: 0.0, through: 1.0, by: 0.05) {
            #expect(abs(SpeedMapping.legacyRatePercent(forMultiplier: SpeedMapping.multiplier(forLegacyRatePercent: p)) - p) < 1e-9)
        }
        #expect(SpeedMapping.legacyRatePercent(forMultiplier: 0.1) == 0)
        #expect(SpeedMapping.legacyRatePercent(forMultiplier: 9) == 1)
        #expect(SpeedMapping.legacyRatePercent(forMultiplier: 0) == 0.5)
    }
}
