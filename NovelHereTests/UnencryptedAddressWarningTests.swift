import Testing
@testable import NovelHere

/// The OpenAI-compatible setup warns under any http address, with or without a key: the
/// book's text goes unencrypted either way (and the key too, once one is typed).
@MainActor
struct UnencryptedAddressWarningTests {
    @Test func anHTTPAddressWarnsWithoutAKey() {
        let setup = OpenAICompatibleSetupModel(finish: {})
        setup.address = "http://192.168.1.10:8000/v1"
        #expect(setup.isUnencrypted)
        let withoutKey = setup.unencryptedWarning
        #expect(withoutKey != nil)

        setup.key = "sk-test"
        let withKey = setup.unencryptedWarning
        #expect(withKey != nil)
        #expect(withKey != withoutKey)
    }

    @Test func anHTTPSAddressOrNoneSaysNothing() {
        let setup = OpenAICompatibleSetupModel(finish: {})
        #expect(setup.unencryptedWarning == nil)
        setup.address = "https://api.example.com/v1"
        setup.key = "sk-test"
        #expect(!setup.isUnencrypted)
        #expect(setup.unencryptedWarning == nil)
    }
}
