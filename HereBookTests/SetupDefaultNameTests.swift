import Foundation
import Listening
import Testing
import TTSConfig
@testable import HereBook

/// Page 3's default name (design-2 §7.7): "Microsoft Azure" and the voice's name in the
/// app's language, the local name in zh-Hans and the display name otherwise.
struct SetupDefaultNameTests {
    private let xiaoxiao = AzureVoiceInfo(
        shortName: "zh-CN-XiaoxiaoMultilingualNeural", displayName: "Xiaoxiao Multilingual", localName: "晓晓 多语言",
        gender: .female, locale: "zh-CN", modelSeries: ["Multilingual"])
    private let jenny = AzureVoiceInfo(
        shortName: "en-US-JennyNeural", displayName: "Jenny", localName: "Jenny", gender: .female, locale: "en-US")

    @Test func zhHansUsesTheLocalName() {
        #expect(AzureSetupText.defaultName(for: xiaoxiao, appLanguage: "zh-Hans") == "Microsoft Azure 晓晓 多语言")
    }

    @Test func englishUsesTheDisplayName() {
        #expect(AzureSetupText.defaultName(for: xiaoxiao, appLanguage: "en") == "Microsoft Azure Xiaoxiao Multilingual")
        #expect(AzureSetupText.defaultName(for: jenny, appLanguage: "zh-Hans") == "Microsoft Azure Jenny")
    }

    @Test func aVoiceWithoutNamesUsesItsID() {
        let bare = AzureVoiceInfo(shortName: "xx-XX-BareNeural", locale: "xx-XX")
        #expect(AzureSetupText.defaultName(for: bare, appLanguage: "en") == "Microsoft Azure xx-XX-BareNeural")
    }

    /// The name follows the voice chosen until the user edits it.
    @Test func theNameFollowsTheVoiceUntilEdited() {
        let setup = AzureSetupModel(presentation: .sheet, defaults: UserDefaults(suiteName: "SetupDefaultNameTests")!) {}
        setup.choose(xiaoxiao)
        #expect(setup.name == AzureSetupText.defaultName(for: xiaoxiao))
        setup.choose(jenny)
        #expect(setup.name == AzureSetupText.defaultName(for: jenny))
        setup.name = "Bedtime"
        setup.choose(xiaoxiao)
        #expect(setup.name == "Bedtime")
        setup.close()
        #expect(setup.key.isEmpty)
    }
}
