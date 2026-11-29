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

    @Test func importedConfigNeverPrintsItsSecret() throws {
        let imported = try #require(TTSConfigImporter.importConfigs(from: Fixture.sampleData()).first)
        #expect(imported.secret == Fixture.fakeKey)
        expectNoSecret(imported)
        expectNoSecret([imported])
        expectNoSecret(Optional(imported))
        expectNoSecret(["config": imported])
        expectNoSecret((imported, 1))
        struct Holder { let config: ImportedCloudConfig }
        expectNoSecret(Holder(config: imported))
        expectNoSecret(imported.kind)
        expectNoSecret(imported.storedJSON)
        expectNoSecret(try #require(imported.azure))
        expectNoSecret(try #require(imported.azure).fingerprint)
        // Still says that there is one.
        #expect(String(describing: imported).contains("<redacted>"))
        #expect(String(describing: imported).contains("01K7ZZ4S2NJ15D0BCJK1X6EH7N"))
    }

    @Test func unsupportedConfigNeverPrintsItsSecret() throws {
        let imported = try importOne(Fixture.sample((Path.url, "https://api.example.com/tts")))
        #expect(imported.secret == Fixture.fakeKey)
        expectNoSecret(imported)
        expectNoSecret(imported.kind)
        expectNoSecret(imported.storedJSON)
        #expect(String(describing: try importOne(imported.storedJSON)).contains("secret: none"))
    }

    @Test func requestsDoNotDescribeTheirHeaders() throws {
        let azure = try #require(try TTSConfigImporter.importConfigs(from: Fixture.sampleData()).first?.azure)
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
        let weird = try importOne(Fixture.sample((["ttsHandles"], "REDACTED_TEST_KEY_0000000000000000-not-a-header")))
        #expect(weird.secret == nil)
    }

    @Test func theSecretAppearsOnlyInAnExplicitExport() throws {
        let imported = try #require(TTSConfigImporter.importConfigs(from: Fixture.sampleData()).first)
        let withSecret = TTSConfigExporter.export(storedJSON: imported.storedJSON, secret: imported.secret)
        #expect(String(decoding: withSecret, as: UTF8.self).contains(Fixture.fakeKey))
        let without = TTSConfigExporter.export(
            storedJSON: imported.storedJSON, secret: nil, edits: ConfigEdits(name: "n", voice: "v", style: .set("s")))
        #expect(!String(decoding: without, as: UTF8.self).contains(Fixture.fakeKey))
    }

    @Test func bundledSampleHoldsOnlyTheFakeKey() throws {
        let sample = try Fixture.sample()
        #expect(sample[path: Path.keyHeader] == .string(Fixture.fakeKey))
        #expect(Fixture.fakeKey.hasPrefix("REDACTED_TEST_KEY"))
    }
}
