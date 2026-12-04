import Foundation
import ListeningContracts
import Testing
import TTSConfig

/// The Keychain item of a config (`ConfigSecrets` as JSON) is read by every build: the
/// shared simulator and a rollback on the phone read what a later build wrote, and this build
/// reads what earlier builds wrote, extra secrets of an imported file included (decision 87).
/// The usage ledgers and limiters are kept by `keyFingerprint`, so its formula is fixed.
@Suite struct KeychainItemFormatTests {
    /// How builds before decision 87 decode the item: `others` is required.
    struct EarlierItem: Decodable {
        var primary: String?
        var others: [JSONValue]
    }

    @Test func anItemWrittenNowReadsInEarlierBuilds() throws {
        let written = try JSONEncoder().encode(ConfigSecrets(primary: keyShapedText))
        let read = try JSONDecoder().decode(EarlierItem.self, from: written)
        #expect(read.primary == keyShapedText)
        #expect(read.others.isEmpty)
        let keyless = try JSONDecoder().decode(EarlierItem.self, from: JSONEncoder().encode(ConfigSecrets(primary: nil)))
        #expect(keyless.primary == nil)
        #expect(keyless.others.isEmpty)
    }

    @Test func anItemAnEarlierBuildWroteReadsNow() throws {
        let imported = Data(#"{"others":[{"token":"placeholder-extra"},"placeholder-other"],"primary":"\#(keyShapedText)"}"#.utf8)
        #expect(try JSONDecoder().decode(ConfigSecrets.self, from: imported).primary == keyShapedText)
        let added = Data(#"{"primary":"\#(keyShapedText)","others":[]}"#.utf8)
        #expect(try JSONDecoder().decode(ConfigSecrets.self, from: added) == ConfigSecrets(primary: keyShapedText))
        let keyless = Data(#"{"others":[]}"#.utf8)
        #expect(try JSONDecoder().decode(ConfigSecrets.self, from: keyless).primary == nil)
    }

    @Test func theKeyFingerprintFormulaIsFixed() {
        #expect(ConfigSecrets(primary: keyShapedText).keyFingerprint == "c7b8151499465986")
        #expect(ConfigSecrets(primary: "0123456789abcdef0123456789abcdef").keyFingerprint == "45c6e080942d4d4a")
    }
}
