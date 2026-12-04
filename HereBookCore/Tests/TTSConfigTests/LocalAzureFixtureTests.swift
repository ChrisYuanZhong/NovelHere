import Foundation
import Testing
@testable import TTSConfig

/// The DEBUG fixture loader (decision 87) that seeds the simulator and gives the live tests
/// their voice: each Azure config of a file with its key, nothing else.
@Suite struct LocalAzureFixtureTests {
    @Test func readsTheConfigAndItsKey() throws {
        let voices = LocalAzureFixture.voices(in: try Fixture.sampleData())
        try #require(voices.count == 1)
        #expect(voices[0].name == "☁️ Azure 晓晓 多语言 Gina")
        #expect(voices[0].key == Fixture.fakeKey)
        #expect(voices[0].config == (try readStored(Fixture.sample()).azure))
    }

    @Test func anArrayKeepsItsOrderAndSkipsWhatIsNotAnAzureVoiceWithAKey() throws {
        let second = try Fixture.sample(
            (["_TTSName"], nil), (Path.keyHeader, nil),
            (["httpConfigs", "headers"], ["OCP-APIM-SUBSCRIPTION-KEY": " top-key\n"]))
        let stepWins = try Fixture.sample(
            (["_TTSName"], "Step"), (["httpConfigs", "headers"], ["Ocp-Apim-Subscription-Key": "top-key"]))
        let keyless = try Fixture.sample((["_TTSName"], "Keyless"), (Path.keyHeader, nil))
        let unsupported = try Fixture.sample((["_TTSName"], "Other"), (Path.url, "https://tts.example.com/v1"))
        let file = JSONValue.array([try Fixture.sample(), 7, second, keyless, unsupported, stepWins])
        let voices = LocalAzureFixture.voices(in: file.serialized())
        #expect(voices.map(\.name) == ["☁️ Azure 晓晓 多语言 Gina", "zh-CN-XiaoxiaoMultilingualNeural", "Step"])
        #expect(voices.map(\.key) == [Fixture.fakeKey, "top-key", Fixture.fakeKey])
    }

    @Test func aFileThatIsNotJSONHasNoVoices() {
        #expect(LocalAzureFixture.voices(in: Data("{not json".utf8)).isEmpty)
        #expect(LocalAzureFixture.voices(in: Data()).isEmpty)
        #expect(LocalAzureFixture.voices(in: Data("\"text\"".utf8)).isEmpty)
    }
}
