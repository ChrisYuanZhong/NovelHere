import Foundation
import Testing
@testable import TTSConfig

/// Runs `body` on a thread with the 512 KB stack that Tasks and background queues get.
func onSmallStack<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        let thread = Thread { continuation.resume(returning: body()) }
        thread.stackSize = 512 * 1024
        thread.start()
    }
}

/// Secrets outside the plain "scalar under a known header name" shape.
@Suite struct SecretRedactionScopeTests {
    private func stored(_ config: ImportedCloudConfig) -> String {
        String(decoding: config.storedJSON.serialized(), as: UTF8.self)
    }

    @Test func headerNameWithTrailingWhitespace() throws {
        let json = try Fixture.sample(
            (Path.stepHeaders, ["Ocp-Apim-Subscription-Key ": .string(Fixture.fakeKey), "X-Microsoft-OutputFormat\t": "riff-24khz-16bit-mono-pcm"]))
        let imported = try importOne(json)
        #expect(imported.azure != nil)
        #expect(imported.secret == Fixture.fakeKey)
        #expect(imported.azure?.outputFormat == "riff-24khz-16bit-mono-pcm")
        #expect(!stored(imported).contains(Fixture.fakeKey))
    }

    @Test(arguments: [
        JSONValue.array([.string(Fixture.fakeKey)]),
        JSONValue.object(["value": .string(Fixture.fakeKey)]),
        JSONValue.array([["nested": [.string(Fixture.fakeKey)]]]),
    ])
    func headerValueThatIsNotAScalar(value: JSONValue) throws {
        let imported = try importOne(Fixture.sample((Path.keyHeader, value)))
        #expect(!stored(imported).contains(Fixture.fakeKey))
        // Nothing usable as a key, but export puts the value back as it was.
        #expect(imported.secret == nil)
        let exported = TTSConfigExporter.exportObject(
            storedJSON: imported.storedJSON, secret: imported.secret, extraSecrets: imported.extraSecrets)
        #expect(exported[path: Path.keyHeader] == value)
    }

    @Test(arguments: ["Subscription", "X-Session-Id", "X-Signature", "Credential", "passwd"])
    func moreSecretHeaderNames(name: String) throws {
        #expect(SecretRedaction.isSecretHeaderName(name))
        let json = try Fixture.sample((Path.stepHeaders + [.key(name)], .string(Fixture.fakeKey)), (Path.keyHeader, nil))
        #expect(!stored(try importOne(json)).contains(Fixture.fakeKey))
    }

    @Test func keyInTheQueryOfAnAzureURL() throws {
        let url = "https://westus.tts.speech.microsoft.com/cognitiveservices/v1?Subscription-Key=\(Fixture.fakeKey)&x=1"
        let imported = try importOne(Fixture.sample((Path.url, .string(url)), (Path.keyHeader, nil)))
        #expect(imported.unsupportedReason == .notAzureEndpoint)
        #expect(!stored(imported).contains(Fixture.fakeKey))
        #expect(imported.destinationHost == "westus.tts.speech.microsoft.com")
        // Everything but the value is kept as written.
        let storedURL = try #require(imported.storedJSON[path: Path.url]?.stringValue)
        #expect(storedURL.hasPrefix("https://westus.tts.speech.microsoft.com/cognitiveservices/v1?Subscription-Key="))
        #expect(storedURL.hasSuffix("&x=1"))
        let exported = TTSConfigExporter.exportObject(
            storedJSON: imported.storedJSON, secret: imported.secret, extraSecrets: imported.extraSecrets)
        #expect(exported[path: Path.url] == .string(url))
    }

    @Test func genericConfigWithTokensInURLParamsAndUserInfo() throws {
        let original = try Fixture.sample(
            (Path.url, "https://user:PASSWORD-1@api.example.com/tts?text=%@content&&token=TOKEN-2&lang=zh#frag"),
            (Path.step + ["params"], ["text": "%@content&", "api_key": "PARAM-3", "access_token": 444_555_666, "speed": 1]),
            (Path.step + ["nextPageParams"], ["Token": ["PARAM-5"]]),
            (["loginUrl"], "https://example.com/login?password=LOGIN-6"),
            (Path.keyHeader, nil))
        let imported = try importOne(original)
        #expect(imported.unsupportedReason != nil)
        let text = stored(imported)
        for secret in ["PASSWORD-1", "TOKEN-2", "PARAM-3", "444555666", "PARAM-5", "LOGIN-6"] {
            #expect(!text.contains(secret), "\(secret) left in stored JSON")
        }
        #expect(imported.destinationHost == "api.example.com")
        #expect(imported.storedJSON[path: Path.step + ["params", "text"]] == "%@content&")
        #expect(imported.storedJSON[path: Path.step + ["params", "speed"]] == 1)
        let exported = TTSConfigExporter.exportObject(
            storedJSON: imported.storedJSON, secret: imported.secret, extraSecrets: imported.extraSecrets)
        #expect(exported == original)
    }

    /// A made-up key: 32 hex digits, the shape of an Azure key. Not a key.
    static let keyShaped = String(repeating: "0a1b2c3d", count: 4)

    struct Place: Sendable, CustomTestStringConvertible {
        var name: String
        var path: [JSONPathKey]
        var value: JSONValue

        var testDescription: String { name }
    }

    static let secretPlaces: [Place] = [
        Place(name: "a member named api_key in httpConfigs", path: Path.step + ["httpConfigs", "body"],
              value: ["api_key": "MEMBER-SECRET-1", "speed": 1]),
        Place(name: "a member named apiKey at the top", path: ["apiKey"], value: "MEMBER-SECRET-1"),
        Place(name: "every string below a secret-looking name", path: ["session"],
              value: ["id": "MEMBER-SECRET-1", "ttl": 3_600, "tags": ["MEMBER-SECRET-1", "a"]]),
        Place(name: "a body template that is JSON", path: Path.step + ["params", "body"],
              value: .string(#"{"api_key":"MEMBER-SECRET-1","text":"%@content&"}"#)),
        Place(name: "a body template that is JSON but for its placeholders", path: Path.step + ["params", "body"],
              value: .string(#"{"text": "%@", "speed": %d, "token" : "MEMBER-SECRET-1"}"#)),
        Place(name: "a form body", path: Path.step + ["params", "body"],
              value: "text=%@content&&api_key=MEMBER-SECRET-1&speed=1"),
        Place(name: "a key-shaped path segment of a URL", path: Path.url,
              value: .string("https://api.example.com/v1/MEMBER-SECRET-1\(keyShaped)/tts?lang=zh")),
    ]

    /// Secrets outside headers and params that a config of an unknown shape may hold: each
    /// is moved into the config's secrets, the rest of the document stays as written, and
    /// an export restores the file exactly.
    @Test(arguments: secretPlaces)
    func aSecretOutsideHeadersAndParamsIsMovedIntoTheSecrets(place: Place) throws {
        let original = try Fixture.sample((place.path, place.value), (Path.keyHeader, nil))
        let imported = try importOne(original)
        #expect(!stored(imported).contains("MEMBER-SECRET-1"))
        #expect(imported.extraSecrets.contains { $0.stringValue?.contains("MEMBER-SECRET-1") == true })
        #expect(imported.secret == nil)
        let exported = TTSConfigExporter.exportObject(storedJSON: imported.storedJSON, secrets: imported.secrets)
        #expect(exported == original)
        // What was stored is stored again unchanged.
        let again = try importOne(imported.storedJSON)
        #expect(again.extraSecrets.isEmpty)
        #expect(again.storedJSON == imported.storedJSON)
    }

    /// Only the secret's own text is replaced: a template keeps its spacing and its
    /// placeholders, a URL its host, its other segments and its query.
    @Test func theRestOfAStringIsKeptAsWritten() throws {
        let body = #"{"text": "%@", "speed": %d, "token" : "MEMBER-SECRET-1"}"#
        let url = "https://api.example.com/v1/\(Self.keyShaped)/tts?lang=zh"
        let imported = try importOne(Fixture.sample(
            (Path.step + ["params", "body"], .string(body)), (Path.url, .string(url)), (Path.keyHeader, nil)))
        // Numbered in the order of the walk: keys sorted, "params" before "url".
        #expect(imported.storedJSON[path: Path.step + ["params", "body"]]
            == .string(#"{"text": "%@", "speed": %d, "token" : "{{HEREBOOK_SECRET:1}}"}"#))
        #expect(imported.storedJSON[path: Path.url] == .string("https://api.example.com/v1/\(SecretRedaction.placeholder(2))/tts?lang=zh"))
        #expect(imported.destinationHost == "api.example.com")
    }

    /// What is not taken for a secret outside headers and params: switches and counts under
    /// secret-looking names, addresses (judged by the URL rules), scripts, SSML, ids.
    @Test func switchesAddressesScriptsAndTemplatesAreLeftAlone() throws {
        let original = try Fixture.sample(
            (["needToken"], "false"), (["tokenLimit"], 4_096), (["useCookie"], "1"),
            (["tokenUrl"], "https://example.com/oauth/token"),
            (Path.script, "@dyn:\nkey=def:[&] @=>;\ntxt=keyword.jxd_executeRegexRules:key;"),
            (Path.step + ["params", "voice"], "zh-CN-XiaoxiaoMultilingualNeural"),
            (Path.step + ["params", "format"], "rate=1&volume=2"))
        let imported = try importOne(original)
        #expect(imported.azure != nil)
        #expect(imported.secret == Fixture.fakeKey)
        #expect(imported.extraSecrets.isEmpty)
        var expected = original
        expected.set(.string(SecretRedaction.placeholder), at: Path.keyHeader)
        #expect(imported.storedJSON == expected)
    }

    /// A script is code: an assignment in it that looks like a form piece is not a secret.
    @Test func aScriptIsNotABody() throws {
        let script = "@dyn:\napi_key=keyword.jxd_executeRegexRules:rule;"
        let imported = try importOne(Fixture.sample((Path.step + ["params", "pre"], .string(script))))
        #expect(imported.storedJSON[path: Path.step + ["params", "pre"]] == .string(script))
        #expect(imported.extraSecrets.isEmpty)
    }

    @Test func keyShapedRunsAreTwentyLettersAndDigitsWithADigit() {
        #expect(SecretRedaction.containsKeyShapedRun("abcdefghij1234567890"))
        #expect(!SecretRedaction.containsKeyShapedRun("abcdefghij123456789"))
        #expect(!SecretRedaction.containsKeyShapedRun("XiaoxiaoMultilingualNeural"))
        #expect(!SecretRedaction.containsKeyShapedRun("abcdefghij-1234567890"))
        #expect(SecretRedaction.containsKeyShapedRun("sk_" + Self.keyShaped))
        #expect(!SecretRedaction.containsKeyShapedRun("cognitiveservices"))
    }

    @Test func keyLikeTextOutsideAnyKnownPlaceIsAtLeastNotCalledASecret() throws {
        // The module cannot know every place a generic config hides a token; it must not
        // pretend otherwise by reporting one.
        let weird = try importOne(Fixture.sample((Path.step + ["note"], "plain text")))
        #expect(weird.extraSecrets.isEmpty)
    }
}

@Suite struct MultipleSecretTests {
    @Test func everySecretGoesBackWhereItCameFrom() throws {
        let headers: JSONValue = [
            "Authorization": "Bearer AAA111", "Cookie": "session=BBB222", "X-Api-Key": "CCC333", "Accept": "audio/mpeg",
        ]
        let original = try Fixture.sample((Path.url, "https://api.example.com/tts"), (Path.stepHeaders, headers))
        let imported = try importOne(original)
        let stored = String(decoding: imported.storedJSON.serialized(), as: UTF8.self)
        for secret in ["AAA111", "BBB222", "CCC333"] { #expect(!stored.contains(secret)) }
        #expect(imported.secret == "Bearer AAA111")
        #expect(imported.extraSecrets.count == 2)

        let exported = TTSConfigExporter.exportObject(
            storedJSON: imported.storedJSON, secret: imported.secret, extraSecrets: imported.extraSecrets)
        #expect(exported == original)
        // Through the Keychain payload as well.
        let payload = try JSONEncoder().encode(imported.secrets)
        let restored = try JSONDecoder().decode(ConfigSecrets.self, from: payload)
        #expect(TTSConfigExporter.exportObject(storedJSON: imported.storedJSON, secrets: restored) == original)
    }

    @Test func anAzureConfigKeepsItsOtherSecretHeader() throws {
        let original = try Fixture.sample(
            (Path.stepHeaders + ["Authorization"], "OTHER999"),
            (["httpConfigs", "headers"], ["Ocp-Apim-Subscription-Key": "top-key"]))
        let imported = try importOne(original)
        #expect(imported.azure != nil)
        #expect(imported.secret == Fixture.fakeKey)
        #expect(imported.storedJSON[path: Path.keyHeader] == .string(SecretRedaction.placeholder))
        let exported = TTSConfigExporter.exportObject(
            storedJSON: imported.storedJSON, secret: imported.secret, extraSecrets: imported.extraSecrets)
        #expect(exported == original)
        // A new key replaces the subscription key only.
        let rotated = TTSConfigExporter.exportObject(
            storedJSON: imported.storedJSON, secret: "new-key", extraSecrets: imported.extraSecrets)
        #expect(rotated[path: Path.keyHeader] == "new-key")
        #expect(rotated[path: Path.stepHeaders + ["Authorization"]] == "OTHER999")
        #expect(rotated[path: ["httpConfigs", "headers", "Ocp-Apim-Subscription-Key"]] == "top-key")
        // Without the secrets nothing leaks and nothing is mixed up.
        let shared = TTSConfigExporter.export(storedJSON: imported.storedJSON, secret: nil)
        for secret in [Fixture.fakeKey, "OTHER999", "top-key"] {
            #expect(!String(decoding: shared, as: UTF8.self).contains(secret))
        }
    }

    @Test func reimportingStoredJSONFindsNothingAndChangesNothing() throws {
        let original = try Fixture.sample(
            (Path.url, "https://api.example.com/tts?token=T1"), (Path.stepHeaders + ["Cookie"], "C2"))
        let first = try importOne(original)
        let again = try importOne(first.storedJSON)
        #expect(again.secret == nil)
        #expect(again.extraSecrets.isEmpty)
        #expect(again.storedJSON == first.storedJSON)
    }

    @Test func secretsNeverPrint() throws {
        let original = try Fixture.sample((Path.stepHeaders + ["Cookie"], "COOKIE-VALUE-77"))
        let imported = try importOne(original)
        var dumped = ""
        dump(imported, to: &dumped)
        dump(imported.secrets, to: &dumped)
        for text in [dumped, "\(imported)", String(reflecting: imported), "\(imported.secrets)", String(reflecting: imported.secrets)] {
            #expect(!text.contains("COOKIE-VALUE-77"))
            #expect(!text.contains(Fixture.fakeKey))
        }
    }
}

/// Input built to exhaust the stack must be turned away, not crash the app.
@Suite struct HostileInputTests {
    private static func nested(open: String, close: String, depth: Int) -> Data {
        Data((String(repeating: open, count: depth) + String(repeating: close, count: depth)).utf8)
    }

    private static func importError(_ data: Data) -> TTSConfigImportError? {
        do throws(TTSConfigImportError) {
            _ = try TTSConfigImporter.importConfigs(from: data)
            return nil
        } catch {
            return error
        }
    }

    @Test(arguments: [100, 300, 400, 511, 600, 100_000])
    func deeplyNestedArrays(depth: Int) async {
        let data = Self.nested(open: "[", close: "]", depth: depth)
        let error = await onSmallStack { Self.importError(data) }
        #expect(error == .invalidJSON)
    }

    @Test(arguments: [100, 200, 300, 500])
    func deeplyNestedObjects(depth: Int) async {
        let data = Data((String(repeating: "{\"a\":", count: depth) + "1" + String(repeating: "}", count: depth)).utf8)
        let error = await onSmallStack { Self.importError(data) }
        #expect(error == .invalidJSON)
    }

    @Test func lenientSyntaxCannotHideTheNesting() async {
        // Comments and single-quoted strings (the JSON5 second attempt) around the brackets.
        let deep = String(repeating: "[", count: 400) + String(repeating: "]", count: 400)
        for text in ["// it's\n\(deep)", "/* ' */ \(deep)", "['a\\'', \(deep)]", "{'k': \(deep)}"] {
            let data = Data(text.utf8)
            let failed = await onSmallStack { (try? JSONValue.parse(data)) == nil }
            #expect(failed, "\(text.prefix(12))")
        }
    }

    @Test func ordinaryNestingStillParses() throws {
        let data = Self.nested(open: "[", close: "]", depth: JSONValue.maxNestingDepth)
        var value = try JSONValue.parse(data)
        var depth = 0
        while let inner = value.arrayValue { depth += 1; value = inner.first ?? .null }
        #expect(depth == JSONValue.maxNestingDepth)
        #expect(throws: JSONParseError.invalidJSON) {
            try JSONValue.parse(Self.nested(open: "[", close: "]", depth: JSONValue.maxNestingDepth + 1))
        }
    }

    @Test func oversizedInputIsRejectedBeforeDecoding() {
        let data = Data("[\"".utf8) + Data(repeating: 0x61, count: JSONValue.maxInputBytes) + Data("\"]".utf8)
        #expect(throws: JSONParseError.invalidJSON) { try JSONValue.parse(data) }
    }

    @Test(arguments: [9, 200, 3_000, 40_000])
    func deeplyNestedTemplate(depth: Int) async throws {
        let template = speak(
            "<voice name=\"zh-CN-XiaoxiaoNeural\">" + String(repeating: "<prosody>", count: depth)
                + "%@content&" + String(repeating: "</prosody>", count: depth) + "</voice>")
        let data = try Fixture.sample(template: template).serialized()
        let reason = await onSmallStack { (try? TTSConfigImporter.importConfigs(from: data))?.first?.unsupportedReason }
        guard case .unsupportedSSML = reason else {
            Issue.record("expected unsupportedSSML, got \(String(describing: reason))")
            return
        }
    }
}

/// Imports that would change what the config says must not be classified as Azure.
@Suite struct SilentChangeTests {
    @Test func attributesOnVoiceOtherThanTheName() throws {
        let template = speak("<voice name=\"zh-CN-XiaoxiaoNeural\" effect=\"eq_car\">%@content&</voice>")
        let reason = try importOne(Fixture.sample(template: template)).unsupportedReason
        #expect(reason == .unsupportedSSML("<voice effect=>"))
    }

    @Test func unknownAttributesOnSpeak() throws {
        let odd = speak("<voice name=\"zh-CN-XiaoxiaoNeural\">%@content&</voice>", attributes: "xml:lang=\"zh-CN\" onlangfailure=\"x\"")
        #expect(try importOne(Fixture.sample(template: odd)).unsupportedReason == .unsupportedSSML("<speak onlangfailure=>"))
        // Namespace declarations change nothing and are common in generated templates.
        let fine = speak(
            "<voice name=\"zh-CN-XiaoxiaoNeural\">%@content&</voice>",
            attributes: "xml:lang=\"zh-CN\" xmlns:emo=\"http://www.w3.org/2009/10/emotionml\"")
        #expect(try importOne(Fixture.sample(template: fine)).azure != nil)
    }

    @Test(arguments: [
        "@dyn:\np=def:重庆@=>虫庆|单于@=>缠于;\ntxt=keyword.jxd_executeRegexRules:p;",
        "@dyn:\np=def:重庆 @=>虫庆;\ntxt=keyword.jxd_executeRegexRules:p;",
        "@dyn:\np=def:&|\\<|长 @=>;\ntxt=keyword.jxd_executeRegexRules:p;",
        "@dyn:\np=def:[a-z]+ @=>;\ntxt=keyword.jxd_executeRegexRules:p;",
        "@dyn:\np=def:.* @=>;\ntxt=keyword.jxd_executeRegexRules:p;",
        "@dyn:\np=def:\\d @=>;\ntxt=keyword.jxd_executeRegexRules:p;",
        "@dyn:\np=def:&;\ntxt=keyword.jxd_executeRegexRules:p;",
    ])
    func scriptsThatRewriteRealTextAreNotTheSanitizer(script: String) throws {
        #expect(DynScript.recognize(script) == nil)
        let imported = try importOne(Fixture.sample((Path.script, .string(script))))
        #expect(imported.unsupportedReason == .unrecognizedDynScript)
    }
}
