import Foundation
import Listening
import Testing
import TTSConfig
@testable import NovelHere

/// The setup's pure parts (design-2 §7.2, §7.5, §7.6): the region list, the voice picker's
/// sections, options a new voice lacks, the draft it saves, and the failure messages.
struct AzureSetupPureTests {
    private func voice(
        _ name: String, _ locale: String, display: String? = nil, styles: [String] = [], roles: [String] = [],
        secondary: [String] = [], multilingual: Bool = false, preview: Bool = false
    ) -> AzureVoiceInfo {
        AzureVoiceInfo(
            shortName: name, displayName: display ?? name, locale: locale, styles: styles, roles: roles,
            secondaryLocales: secondary, status: preview ? "Preview" : "GA", modelSeries: multilingual ? ["Multilingual"] : [])
    }

    // MARK: Regions

    @Test func everyRegionIsInOneSection() {
        let sections = AzureRegionSections.sections(matching: "")
        #expect(sections.map(\.geography) == AzureRegion.Geography.allCases)
        #expect(sections.flatMap(\.regions).count == AzureRegion.all.count)
    }

    @Test func searchFindsByIDAndName() {
        #expect(AzureRegionSections.sections(matching: "eastasia").flatMap(\.regions).map(\.id) == ["eastasia", "southeastasia"])
        #expect(AzureRegionSections.sections(matching: "westus2").flatMap(\.regions).map(\.id) == ["westus2"])
        let east = AzureRegionSections.sections(matching: "East").flatMap(\.regions).map(\.id)
        #expect(east.contains("eastus") && east.contains("eastasia") && !east.contains("westus"))
        #expect(AzureRegionSections.sections(matching: "zzzz").isEmpty)
    }

    @Test func aTypedRegionIsAcceptedOnlyInTheAzureForm() {
        #expect(AzureSetupModel.choice(fromID: "eastasia") == .listed(AzureRegion.region(id: "eastasia")!))
        #expect(AzureSetupModel.choice(fromID: "newregion1") == .other(id: "newregion1"))
        #expect(AzureSetupModel.choice(fromID: "East Asia") == nil)
        #expect(AzureSetupModel.choice(fromID: "ab") == nil)
    }

    // MARK: The voice picker

    @Test func appLanguageAndRegionComeFirst() {
        let voices = [
            voice("fr-FR-DeniseNeural", "fr-FR"), voice("en-US-JennyNeural", "en-US"),
            voice("zh-HK-HiuMaanNeural", "zh-HK"), voice("zh-CN-YunxiNeural", "zh-CN"),
            voice("zh-TW-HsiaoChenNeural", "zh-TW"), voice("yue-CN-XiaoMinNeural", "yue-CN"),
            voice("de-DE-KatjaNeural", "de-DE"), voice("en-GB-SoniaNeural", "en-GB"),
        ]
        func locales(_ language: String) -> [String] {
            AzureVoiceSections.sections(of: voices, matching: "", scope: .all, appLanguage: language).map(\.locale)
        }
        #expect(locales("en-US").prefix(2) == ["en-US", "en-GB"])
        #expect(locales("en_GB").prefix(2) == ["en-GB", "en-US"])
        #expect(locales("zh-Hant-HK").first == "zh-HK")
        #expect(locales("zh-Hans-US").first == "zh-CN")
        #expect(locales("fr").first == "fr-FR")
        #expect(Set(locales("fr").dropFirst().prefix(2)) == ["en-GB", "en-US"])
        #expect(locales("zh-Hant-HK").prefix(3) == ["zh-HK", "zh-TW", "zh-CN"])
        #expect(Set(locales("zh-Hans").dropFirst(3).prefix(2)) == ["en-GB", "en-US"])
    }

    @Test func fixedSpeedVoicesComeLastInTheirSection() {
        let voices = [
            voice("zh-CN-Xiaoxiao:DragonLatestNeural", "zh-CN", display: "Aaa"),
            voice("zh-CN-YunxiNeural", "zh-CN", display: "Yunxi"),
            voice("zh-CN-XiaoxiaoNeural", "zh-CN", display: "Xiaoxiao"),
        ]
        let section = AzureVoiceSections.sections(of: voices, matching: "", scope: .all, appLanguage: "en")[0]
        #expect(section.voices.map(\.shortName) == ["zh-CN-XiaoxiaoNeural", "zh-CN-YunxiNeural", "zh-CN-Xiaoxiao:DragonLatestNeural"])
    }

    @Test func scopesAndSearchFilter() {
        let voices = [
            voice("zh-CN-XiaoxiaoMultilingualNeural", "zh-CN", display: "Xiaoxiao Multilingual", multilingual: true),
            voice("en-US-AvaMultilingualNeural", "en-US", display: "Ava Multilingual", multilingual: true),
            voice("en-US-JennyNeural", "en-US", display: "Jenny"),
            voice("wuu-CN-XiaotongNeural", "wuu-CN", display: "Xiaotong"),
        ]
        func names(_ query: String, _ scope: AzureVoiceScope) -> Set<String> {
            Set(AzureVoiceSections.sections(of: voices, matching: query, scope: scope, appLanguage: "en").flatMap(\.voices).map(\.shortName))
        }
        #expect(names("", .chinese) == ["zh-CN-XiaoxiaoMultilingualNeural", "wuu-CN-XiaotongNeural"])
        #expect(names("", .multilingual) == ["zh-CN-XiaoxiaoMultilingualNeural", "en-US-AvaMultilingualNeural"])
        #expect(names("jenny", .all) == ["en-US-JennyNeural"])
        #expect(names("en-US", .multilingual) == ["en-US-AvaMultilingualNeural"])
        #expect(names("", .all).count == 4)
    }

    @Test func rowDetailsNameGenderMultilingualAndPreview() {
        let ava = AzureVoiceInfo(
            shortName: "en-US-AvaMultilingualNeural", gender: .female, locale: "en-US", status: "Preview",
            modelSeries: ["Multilingual"])
        let details = AzureSetupText.details(ava)
        #expect(details.contains(AzureSetupText.gender(.female)))
        #expect(details.contains(String(localized: "Multilingual")))
        #expect(details.contains(String(localized: "Preview")))
        #expect(AzureSetupText.details(AzureVoiceInfo(shortName: "x-Y-Z", locale: "x-Y")).isEmpty)
    }

    // MARK: Options

    @Test func optionsTheNewVoiceLacksAreReset() {
        var values = AzureOptionValues()
        values.style = "cheerful"
        values.styleDegree = 1.5
        values.role = "Girl"
        values.speakingLanguage = "en-US"
        values.pitchPercent = 10
        let plain = voice("zh-CN-YunjianNeural", "zh-CN", styles: ["sad"])
        let (reset, wasReset) = values.adapted(to: plain)
        #expect(wasReset)
        #expect(reset.style == nil && reset.styleDegree == 1 && reset.role == nil && reset.speakingLanguage == nil)
        #expect(reset.pitchPercent == 10)

        let fixed = voice("zh-CN-Xiaoxiao:DragonLatestNeural", "zh-CN")
        #expect(values.adapted(to: fixed).values.pitchPercent == 0)

        let rich = voice(
            "zh-CN-XiaoxiaoMultilingualNeural", "zh-CN", styles: ["cheerful"], roles: ["Girl"], secondary: ["en-US"],
            multilingual: true)
        let kept = values.adapted(to: rich)
        #expect(!kept.wasReset)
        #expect(kept.values == values)
    }

    @Test func theDraftHoldsTheOptionsAsAzureTakesThem() {
        var values = AzureOptionValues()
        values.pitchPercent = -15
        values.style = "cheerful"
        values.styleDegree = 1
        values.speakingLanguage = "zh-CN"
        values.outputFormat = AzureAudioQuality.high.rawValue
        values.laterRequestSize = 600
        let config = values.config(
            host: "eastasia.tts.speech.microsoft.com", region: "eastasia", voice: "zh-CN-XiaoxiaoMultilingualNeural",
            display: "Xiaoxiao Multilingual")
        #expect(config.pitch == "-15%")
        #expect(config.style == "cheerful")
        #expect(config.styleDegree == nil)
        #expect(config.speakingLanguage == "zh-CN")
        #expect(config.outputFormat == "audio-24khz-96kbitrate-mono-mp3")
        #expect(config.maxRequestCharacters == 600)
        #expect(config.serverRate == nil)
        #expect(config.voiceChoices == [AzureVoiceConfig.VoiceChoice(name: "zh-CN-XiaoxiaoMultilingualNeural", display: "Xiaoxiao Multilingual")])

        values.styleDegree = 1.5
        let fixed = values.config(
            host: "eastasia.tts.speech.microsoft.com", region: "eastasia", voice: "zh-CN-Xiaoxiao:DragonLatestNeural",
            display: "Xiaoxiao")
        #expect(fixed.pitch == nil)
        #expect(fixed.styleDegree == "1.5")
    }

    @Test func qualitiesAreTheThreeFormats() {
        #expect(AzureAudioQuality(format: AzureVoiceConfig.defaultOutputFormat) == .standard)
        #expect(AzureAudioQuality.allCases.map(\.megabytesPerHour) == [14, 22, 43])
        #expect(AzureAudioQuality(format: "riff-24khz-16bit-mono-pcm") == nil)
    }

    @Test func pitchReadsWithItsSign() {
        #expect(AzureSetupText.pitch(10).hasPrefix("+"))
        #expect(AzureSetupText.pitch(-5).hasPrefix("−"))
        #expect(!AzureSetupText.pitch(0).hasPrefix("+"))
    }

    // MARK: How to Get a Key (decision 114)

    @Test func keyGuideFollowsAppLanguage() {
        #expect(AzureKeyGuide.url(appLanguage: "zh-Hans").absoluteString == "https://chrisyuanzhong.github.io/NovelHere/azure-zh.html")
        #expect(AzureKeyGuide.url(appLanguage: "en").absoluteString == "https://chrisyuanzhong.github.io/NovelHere/azure.html")
    }

    // MARK: Failures

    @Test func everyFailureButCancelHasAMessage() {
        let failures: [CloudCallFailure] = [
            .needsConsent, .offline, .cannotReach, .noSuchRegion(regionID: "abc"), .blockedNetwork,
            .keyRejected(regionID: "eastasia"), .resourceRefused, .busy, .serverProblem, .badRequest(status: 400),
            .noVoices, .badAudio, .invalidKey, .missingKey, .keyUnavailable, .spendGuard, .answeringAnotherRequest,
        ]
        for failure in failures {
            #expect(AzureSetupText.message(failure)?.isEmpty == false)
        }
        #expect(AzureSetupText.message(.canceled) == nil)
        #expect(AzureSetupText.message(.noSuchRegion(regionID: "abc"))?.contains("abc") == true)
        #expect(AzureSetupText.message(.keyRejected(regionID: "eastasia"))?.contains(AzureSetupText.regionName(id: "eastasia")) == true)
    }
}
