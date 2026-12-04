import Foundation
import Testing
@testable import TTSConfig

/// The key must never show up in anything that might be printed or logged.
@Suite struct SecretHygieneTests {
    private func rendered<T>(_ value: T) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        return [String(describing: value), String(reflecting: value), "\(value)", dumped]
    }

    private func expectNoSecret<T>(_ value: T, sourceLocation: SourceLocation = #_sourceLocation) {
        for text in rendered(value) {
            #expect(!text.contains(Fixture.fakeKey), sourceLocation: sourceLocation)
        }
    }

    @Test func aKeychainItemNeverPrintsItsKey() {
        let secrets = ConfigSecrets(primary: Fixture.fakeKey)
        expectNoSecret(secrets)
        expectNoSecret([secrets])
        expectNoSecret(Optional(secrets))
        struct Holder { let secrets: ConfigSecrets }
        expectNoSecret(Holder(secrets: secrets))
    }

    @Test func aFixtureVoiceNeverPrintsItsKey() throws {
        let voice = try #require(LocalAzureFixture.voices(in: Fixture.sampleData()).first)
        #expect(voice.key == Fixture.fakeKey)
        expectNoSecret(voice)
        expectNoSecret([voice])
        expectNoSecret(voice.config)
        #expect(String(describing: voice).contains("<redacted>"))
    }

    @Test func requestsDoNotDescribeTheirHeaders() throws {
        let azure = try #require(try readStored(Fixture.sample()).azure)
        let synthesis = try AzureRequestBuilder.makeRequest(text: "你好", config: azure, secret: Fixture.fakeKey)
        let voices = try AzureRequestBuilder.voicesListRequest(config: azure, secret: Fixture.fakeKey)
        for request in [synthesis, voices] {
            #expect(!String(describing: request).contains(Fixture.fakeKey))
            #expect(!String(reflecting: request).contains(Fixture.fakeKey))
            #expect(request.url?.absoluteString.contains(Fixture.fakeKey) == false)
        }
        // The key is in the header only, never in the body.
        #expect(!String(decoding: synthesis.httpBody ?? Data(), as: UTF8.self).contains(Fixture.fakeKey))
    }

    @Test func errorsCarryNoSecret() throws {
        var config = plainConfig()
        config.host = "example.com"
        #expect(throws: AzureRequestError.self) {
            do {
                _ = try AzureRequestBuilder.makeRequest(text: "你好", config: config, secret: Fixture.fakeKey)
            } catch {
                #expect(!String(describing: error).contains(Fixture.fakeKey))
                #expect(!String(reflecting: error).contains(Fixture.fakeKey))
                throw error
            }
        }
    }

    @Test func bundledSampleHoldsOnlyTheFakeKey() throws {
        let sample = try Fixture.sample()
        #expect(sample[path: Path.keyHeader] == .string(Fixture.fakeKey))
        #expect(Fixture.fakeKey.hasPrefix("REDACTED_TEST_KEY"))
    }
}
