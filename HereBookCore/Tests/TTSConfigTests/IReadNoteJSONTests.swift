import CoreModel
import Foundation
import Testing
@testable import TTSConfig

/// The row Add Voice stores and the voice editor writes again (`makeIReadNoteJSON`): in the
/// other app's format, read back by the stored-row reader as the same voice, with no key.
@Suite struct IReadNoteJSONTests {
    @Test func ownConfigRoundTrips() throws {
        var config = styledConfig()
        config.maxRequestCharacters = 640
        config.legacyRatePercent = 0.25
        config.voiceChoices = [.init(name: "zh-CN-XiaoxiaoNeural", display: "晓晓")]
        let json = config.makeIReadNoteJSON(name: "My Azure", id: "ID-1", group: "Mine")
        #expect(json["_TTSConfigID"] == "ID-1")
        #expect(json["_TTSName"] == "My Azure")
        #expect(json["ttsConfigGroup"] == "Mine")
        var expected = config
        expected.userAgent = AzureRequestBuilder.defaultUserAgent
        #expect(try readStored(json).azure == expected)
    }

    /// design-2 §7.6: the regenerated JSON keeps the speaking language, so an edited
    /// config keeps it after it is written and read again.
    @Test func ownConfigKeepsItsSpeakingLanguage() throws {
        var config = styledConfig()
        config.voice = "zh-CN-XiaoxiaoMultilingualNeural"
        config.speakingLanguage = "zh-CN"
        config.serverRate = nil
        config.legacyRatePercent = 0.5
        let json = config.makeIReadNoteJSON(name: "Lang", id: "ID-2")
        #expect(json[path: Path.template]?.stringValue?.contains(
            "<mstts:express-as style=\"cheerful\" styledegree=\"2\" role=\"Girl\">"
                + "<lang xml:lang=\"zh-CN\"><prosody pitch=\"+5%\">%@content&</prosody></lang>") == true)
        let read = try readStored(json).azure
        var expected = config
        expected.userAgent = AzureRequestBuilder.defaultUserAgent
        #expect(read == expected)
        #expect(read?.fingerprint == config.fingerprint)
    }

    @Test func ownConfigUsesTheFormatsFieldNames() throws {
        let json = plainConfig().makeIReadNoteJSON(name: "N", id: "ID-3")
        #expect(json["_ClassName"] == "JxdAdvCustomTTS")
        #expect(json["_TTSName"] == "N")
        #expect(json["_TTSConfigID"] == "ID-3")
        #expect(json["ttsConfigGroup"] == "Azure")
        #expect(json["maxWordCount"] == .string(String(RequestSize.defaultCharacters)))
        #expect(json["ratePercent"] == 0.5)
        #expect(json[path: Path.url] == "https://westus.tts.speech.microsoft.com/cognitiveservices/v1")
        #expect(json[path: Path.step + ["method"]] == 0)
        #expect(json[path: Path.step + ["parser", "playData"]] == "ResponseData")
        #expect(json[path: Path.step + ["httpConfigs", "customFormatParams"]] == "params[text]")
        #expect(json[path: Path.stepHeaders + ["Content-Type"]] == "application/ssml+xml")
        #expect(json[path: Path.template]?.stringValue ==
            "<speak version=\"1.0\" xmlns=\"http://www.w3.org/2001/10/synthesis\" xml:lang=\"zh-CN\">"
            + "<voice name=\"zh-CN-XiaoxiaoNeural\">%@content&</voice></speak>")
        // No key and no key header: requests take the key from the Keychain.
        #expect(json[path: Path.stepHeaders]?.objectValue?.keys.sorted()
            == ["Content-Type", "User-Agent", "X-Microsoft-OutputFormat"])
        #expect(json[path: ["httpConfigs", "headers"]] == [:])
    }

    @Test func ownChinaCloudConfigRoundTrips() throws {
        let config = AzureVoiceConfig(
            host: AzureVoiceConfig.host(forRegion: "chinanorth3", chinaCloud: true), region: "chinanorth3",
            voice: "zh-CN-YunyangNeural", userAgent: "HereBook")
        let azure = try readStored(config.makeIReadNoteJSON(name: "CN", id: "ID-4")).azure
        #expect(azure?.host == "chinanorth3.tts.speech.azure.cn")
        #expect(azure?.language == "zh-CN")
    }
}
