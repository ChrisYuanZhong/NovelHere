import Foundation
import Testing
@testable import TTSConfig

/// design-2 §7.4: the region's voice list, decoded for the picker. The fixture is a trimmed
/// copy of the public list Microsoft returns (68 voices: every zh-CN voice, a few others,
/// the one deprecated voice); it holds no key.
@Suite struct AzureVoiceInfoTests {
    static func fixture() throws -> [AzureVoiceInfo] {
        try AzureVoiceInfo.decodeList(Fixture.data("voices-sample.json"))
    }

    @Test func theSavedListDecodes() throws {
        let voices = try Self.fixture()
        // 68 in the file; the deprecated en-GB-MiaNeural is dropped.
        #expect(voices.count == 67)
        #expect(!voices.contains { $0.shortName == "en-GB-MiaNeural" })
        #expect(voices.count { $0.isFixedSpeed } == 24)
        // Every HD voice has a ':' in its name: the rule needs nothing else today.
        #expect(voices.count { $0.isFixedSpeedByType } == 10)
        #expect(!voices.contains { $0.isUnexpectedHD })
        #expect(voices.count { $0.isPreview } == 24)

        let xiaoxiao = try #require(voices.first { $0.shortName == "zh-CN-XiaoxiaoMultilingualNeural" })
        #expect(xiaoxiao.displayName == "Xiaoxiao Multilingual")
        #expect(xiaoxiao.localName == "晓晓 多语言")
        #expect(xiaoxiao.gender == .female)
        #expect(xiaoxiao.locale == "zh-CN")
        #expect(xiaoxiao.localeName == "Chinese (Mandarin, Simplified)")
        #expect(xiaoxiao.styles == ["affectionate", "cheerful", "empathetic", "excited", "poetry-reading", "sorry", "story"])
        #expect(xiaoxiao.secondaryLocales.count == 92)
        #expect(xiaoxiao.sampleRateHertz == 24_000)
        #expect(xiaoxiao.modelSeries == ["Multilingual"])
        #expect(xiaoxiao.isMultilingual && xiaoxiao.isGA && !xiaoxiao.isFixedSpeed)
        // Its own locale first, each once (zh-CN is also among its secondary locales).
        #expect(xiaoxiao.speakingLanguages.first == "zh-CN")
        #expect(xiaoxiao.speakingLanguages.count == 92)

        let yunxi = try #require(voices.first { $0.shortName == "zh-CN-YunxiNeural" })
        #expect(yunxi.roles == ["Narrator", "YoungAdultMale", "Boy"])
        #expect(!yunxi.isMultilingual)
        #expect(yunxi.speakingLanguages == ["zh-CN"])

        let dragon = try #require(voices.first { $0.shortName == "zh-CN-Xiaoqi:DragonLatestNeural" })
        #expect(dragon.isFixedSpeed && !dragon.isFixedSpeedByType)
        let mai = try #require(voices.first { $0.shortName == "zh-CN-Bo:MAI-Voice-2" })
        #expect(mai.isFixedSpeed && mai.isFixedSpeedByType)
    }

    /// The whole list as saved by the measurement spike, when it is on this Mac (it is not
    /// in the repository): 912 voices, 911 after the deprecated one, 351 Fixed Speed.
    @Test func theFullSavedListWhenPresent() throws {
        let url = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Spikes/azure-measure/out/C-voices-full.json")
        guard let data = try? Data(contentsOf: url) else { return }
        let voices = try AzureVoiceInfo.decodeList(data)
        #expect(voices.count == 911)
        #expect(voices.count { $0.isFixedSpeed } == 351)
        #expect(!voices.contains { $0.isUnexpectedHD })
        #expect(AzureVoiceInfo.defaultVoice(in: voices, appLocale: "zh-CN")?.shortName == "zh-CN-XiaoxiaoMultilingualNeural")
    }

    @Test func numbersMayBeStringsOrNumbersAndMostFieldsMayBeMissing() throws {
        let json = """
            [{"ShortName":"xx-XX-OneNeural","Locale":"xx-XX","SampleRateHertz":16000,"Gender":"Neutral",
              "VoiceTag":{"ModelSeries":"Multilingual"},"Unknown":{"a":[1,2]}},
             {"ShortName":"xx-XX-TwoNeural","Locale":"xx-XX","SampleRateHertz":"48000","StyleList":"calm"},
             {"ShortName":"xx-XX-Three:MAI-Voice-2","Locale":"xx-XX"},
             {"Locale":"xx-XX"}, {"ShortName":"no-locale"}, {"ShortName":"","Locale":"xx-XX"}, 7, "text",
             {"ShortName":"xx-XX-OldNeural","Locale":"xx-XX","Status":"deprecated"}]
            """
        let voices = try AzureVoiceInfo.decodeList(Data(json.utf8))
        #expect(voices.map(\.shortName) == ["xx-XX-OneNeural", "xx-XX-TwoNeural", "xx-XX-Three:MAI-Voice-2"])
        #expect(voices[0].sampleRateHertz == 16_000)
        #expect(voices[0].gender == .neutral)
        #expect(voices[0].isMultilingual)
        #expect(voices[0].displayName == nil && voices[0].status == nil && voices[0].styles.isEmpty)
        #expect(voices[1].sampleRateHertz == 48_000)
        #expect(voices[1].styles == ["calm"])
        #expect(voices[2].isFixedSpeed)
        #expect(try AzureVoiceInfo.decodeList(Data("[]".utf8)) == [])
    }

    @Test(arguments: ["", "<html>sign in</html>", "{\"voices\":[]}", "null"])
    func whatIsNotAListIsAnError(body: String) {
        #expect(throws: AzureVoiceInfo.DecodeError.notAVoiceList) { try AzureVoiceInfo.decodeList(Data(body.utf8)) }
    }

    // MARK: The default voice

    @Test func multilingualDefaultsFollowRegionThenLanguage() {
        let us = AzureVoiceInfo(shortName: "en-US-AvaMultilingualNeural", locale: "en-US", modelSeries: ["Multilingual"])
        let uk = AzureVoiceInfo(shortName: "en-GB-AdaMultilingualNeural", locale: "en-GB", secondaryLocales: ["fr-FR"])
        let local = AzureVoiceInfo(shortName: "en-GB-SoniaNeural", locale: "en-GB")
        #expect(AzureVoiceInfo.defaultVoice(in: [us, local, uk], appLocale: "en-GB") == uk)
        #expect(AzureVoiceInfo.defaultVoice(in: [local, us], appLocale: "en-GB") == us)
        #expect(AzureVoiceInfo.defaultVoice(in: [uk, us], appLocale: "en") == us)
        #expect(AzureVoiceInfo.defaultVoice(in: [local], appLocale: "en-US") == local)
    }

    @Test func theDefaultVoice() throws {
        let voices = try Self.fixture()
        #expect(AzureVoiceInfo.defaultVoice(in: voices, appLocale: "zh-CN")?.shortName == "zh-CN-XiaoxiaoMultilingualNeural")

        #expect(AzureVoiceInfo.defaultVoice(in: voices, appLocale: "en-US")?.shortName == "en-US-AvaMultilingualNeural")
        #expect(AzureVoiceInfo.defaultVoice(in: voices, appLocale: "fr-FR")?.shortName == "fr-FR-DeniseNeural")
        let noMultilingual = voices.filter { !$0.isMultilingual }
        #expect(AzureVoiceInfo.defaultVoice(in: noMultilingual, appLocale: "zh-Hans")?.shortName == "zh-CN-XiaoxiaoNeural")

        // Without either: the first generally available zh-CN voice that can change speed.
        let noXiaoxiao = noMultilingual.filter { $0.shortName != "zh-CN-XiaoxiaoNeural" }
        #expect(AzureVoiceInfo.defaultVoice(in: noXiaoxiao, appLocale: "zh-CN")?.shortName == "zh-CN-YunxiNeural")

        // No zh-CN voice: the first that is not Fixed Speed. Never a Fixed Speed voice.
        let elsewhere = [
            AzureVoiceInfo(shortName: "en-US-Ava:MAI-Voice-2", locale: "en-US", status: "GA"),
            AzureVoiceInfo(shortName: "zh-CN-Bo:MAI-Voice-2", locale: "zh-CN", status: "GA"),
            AzureVoiceInfo(shortName: "en-US-AvaNeural", locale: "en-US", status: "Preview"),
        ]
        #expect(AzureVoiceInfo.defaultVoice(in: elsewhere, appLocale: "zh-CN")?.shortName == "en-US-AvaNeural")
        #expect(AzureVoiceInfo.defaultVoice(in: Array(elsewhere.prefix(2)), appLocale: "zh-CN") == nil)
        #expect(AzureVoiceInfo.defaultVoice(in: [], appLocale: "zh-CN") == nil)
    }

    @Test func theNameShownFollowsTheAppsLanguage() throws {
        let xiaoxiao = try #require(try Self.fixture().first { $0.shortName == "zh-CN-XiaoxiaoMultilingualNeural" })
        #expect(xiaoxiao.name(forAppLanguage: "zh-Hans") == "晓晓 多语言")
        #expect(xiaoxiao.name(forAppLanguage: "zh_Hans_CN") == "晓晓 多语言")
        #expect(xiaoxiao.name(forAppLanguage: "en") == "Xiaoxiao Multilingual")
        #expect(xiaoxiao.name(forAppLanguage: nil) == "Xiaoxiao Multilingual")
        #expect(AzureVoiceInfo(shortName: "x-Y-ZNeural", locale: "x-Y").name(forAppLanguage: "en") == "x-Y-ZNeural")
    }

    /// The app's cache keeps the decoded voices in their own shape.
    @Test func theCacheShapeRoundTrips() throws {
        let voices = try Self.fixture()
        let data = try JSONEncoder().encode(voices)
        #expect(try JSONDecoder().decode([AzureVoiceInfo].self, from: data) == voices)
    }
}
