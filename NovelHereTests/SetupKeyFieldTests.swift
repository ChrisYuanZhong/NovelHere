import Foundation
import Testing
@testable import NovelHere

/// The setups' key fields: empty while a page is pushed over the key page, so Password
/// AutoFill never offers to save the key as the field leaves the window; the key itself is
/// kept and shown again (masked) when the page is back.
@MainActor
struct SetupKeyFieldTests {
    @Test func openAIKeyFieldIsEmptyOnlyWhileCovered() {
        let setup = OpenAICompatibleSetupModel(finish: {})
        setup.keyFieldText = "sk-test"
        #expect(setup.key == "sk-test")
        #expect(setup.keyFieldHoldsKey)

        setup.showsConsent = true
        #expect(setup.keyFieldText.isEmpty)
        #expect(!setup.keyFieldHoldsKey)
        setup.showsConsent = false
        setup.showsVoicePage = true
        #expect(setup.keyFieldText.isEmpty)
        setup.showsVoicePage = false
        #expect(setup.keyFieldText == "sk-test")
        // What's an OpenAI-Compatible Server? (decision 124).
        setup.showsGuide = true
        #expect(setup.keyFieldText.isEmpty)
        #expect(!setup.keyFieldHoldsKey)
        setup.keyFieldText = ""
        #expect(setup.key == "sk-test")
        setup.showsGuide = false
        #expect(setup.keyFieldText == "sk-test")
    }

    @Test func openAICoveredFieldDoesNotChangeTheKey() {
        let setup = OpenAICompatibleSetupModel(finish: {})
        setup.key = "sk-test"
        setup.showsVoicePage = true
        // The emptied field writing back as it ends editing.
        setup.keyFieldText = ""
        #expect(setup.key == "sk-test")
    }

    @Test func noKeyAllowsSwipingAway() {
        let setup = OpenAICompatibleSetupModel(finish: {})
        #expect(!setup.keyFieldHoldsKey)
    }

    @Test func azureKeyFieldIsEmptyOnlyWhileCovered() throws {
        let defaults = try #require(UserDefaults(suiteName: "SetupKeyFieldTests"))
        let setup = AzureSetupModel(defaults: defaults, finish: {})
        setup.keyFieldText = "abc123"
        #expect(setup.key == "abc123")
        #expect(setup.keyFieldHoldsKey)

        for cover in [\AzureSetupModel.showsConsent, \.showsRegionList, \.showsVoicePage, \.showsKeyGuide] {
            setup[keyPath: cover] = true
            #expect(setup.keyFieldText.isEmpty)
            #expect(!setup.keyFieldHoldsKey)
            setup.keyFieldText = ""
            #expect(setup.key == "abc123")
            setup[keyPath: cover] = false
            #expect(setup.keyFieldText == "abc123")
        }
    }
}
