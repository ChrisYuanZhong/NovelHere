import CoreModel
import Foundation
import Testing
@testable import TTSConfig

/// An OpenAI-compatible server's voice (decision 96): addresses, the request, the
/// fingerprint, the stored row and the frozen settings of a download.
@Suite struct OpenAICompatibleVoiceConfigTests {
    static let qwen = OpenAICompatibleVoiceConfig(
        baseURL: "http://s-desktop.example.ts.net:8000/v1", model: "qwen3-tts-1.7b", voice: "vivian",
        voiceChoices: [.init(name: "vivian", display: "Vivian (Mandarin)"), .init(name: "aiden")])

    // MARK: Addresses

    @Test(arguments: [
        ("http://host:8000/v1/audio/speech", "http://host:8000/v1"),
        ("http://host:8000/v1/", "http://host:8000/v1"),
        ("http://HOST:8000", "http://host:8000/v1"),
        ("host.example.com/v1", "https://host.example.com/v1"),
        ("https://api.example.com/openai/v1/audio", "https://api.example.com/openai/v1"),
        (" http://192.168.1.10:8880/v1 ", "http://192.168.1.10:8880/v1"),
    ])
    func addressesAreNormalized(typed: String, expected: String) {
        #expect(OpenAICompatibleVoiceConfig.normalizedBaseURL(typed) == expected)
    }

    @Test(arguments: [
        "", "ftp://host/v1", "http://user:pass@host/v1", "http://host/v1?x=1", "http://host/v1#a",
        "http://ho st/v1", "http://host:70000/v1", "http://",
    ])
    func badAddressesAreRefused(typed: String) {
        #expect(OpenAICompatibleVoiceConfig.normalizedBaseURL(typed) == nil)
    }

    @Test func theServerIsKnownByItsOrigin() {
        let config = Self.qwen
        #expect(config.host == "http://s-desktop.example.ts.net:8000")
        #expect(OpenAICompatibleVoiceConfig.isOrigin(config.host))
        #expect(!OpenAICompatibleVoiceConfig.isOrigin("westus.tts.speech.microsoft.com"))
        #expect(config.speechURL?.absoluteString == "http://s-desktop.example.ts.net:8000/v1/audio/speech")
        #expect(config.modelsURL?.absoluteString == "http://s-desktop.example.ts.net:8000/v1/models")
        #expect(config.isUnencrypted)
        // One keyless identity per server: the same origin gives the same, another another.
        let keyless = OpenAICompatibleVoiceConfig.keylessFingerprint(baseURL: config.baseURL)
        #expect(keyless.count == 16)
        #expect(keyless == OpenAICompatibleVoiceConfig.keylessFingerprint(baseURL: "http://S-DESKTOP.example.ts.net:8000/v2"))
        #expect(keyless != OpenAICompatibleVoiceConfig.keylessFingerprint(baseURL: "http://other:8000/v1"))
    }

    // MARK: The request

    @Test func theBodyHasTheAPIsMembersOverTheExtraFields() throws {
        var config = Self.qwen
        config.extraFields = ["language": "Chinese", "voice": "ignored", "instructions": "calm"]
        config.serverRate = "1.35"
        let body = config.body(for: "你好。")
        #expect(body["model"] == "qwen3-tts-1.7b")
        #expect(body["voice"] == "vivian")
        #expect(body["input"] == "你好。")
        #expect(body["response_format"] == "mp3")
        #expect(body["language"] == "Chinese")
        #expect(body["instructions"] == "calm")
        #expect(body["speed"]?.looseDouble == 1.35)
        // At 1× no speed is sent; a server that doesn't take it never gets one.
        config.serverRate = nil
        #expect(config.body(for: "a")["speed"] == nil)
        var fixed = Self.qwen
        fixed.sendsSpeed = false
        fixed.serverRate = "1.5"
        #expect(fixed.body(for: "a")["speed"] == nil)
        // The API's range.
        config.serverRate = "9"
        #expect(config.body(for: "a")["speed"]?.looseDouble == 4)
    }

    @Test func theInitializerKeepsTheFixedMembersOutOfTheExtraFields() {
        let config = OpenAICompatibleVoiceConfig(
            baseURL: "http://h/v1", model: "m", voice: "v", extraFields: ["model": "x", "speed": 2, "lang_code": "z"])
        #expect(config.extraFields == ["lang_code": "z"])
    }

    @Test func theRequestCarriesTheKeyOnlyWhenThereIsOne() throws {
        let keyless = try OpenAICompatibleRequestBuilder.makeRequest(text: "Hello.", config: Self.qwen, secret: nil)
        #expect(keyless.httpMethod == "POST")
        #expect(keyless.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(keyless.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(keyless.url == Self.qwen.speechURL)
        let body = try JSONValue.parse(try #require(keyless.httpBody))
        #expect(body["input"] == "Hello.")
        let keyed = try OpenAICompatibleRequestBuilder.makeRequest(text: "Hello.", config: Self.qwen, secret: "sk-local")
        #expect(keyed.value(forHTTPHeaderField: "Authorization") == "Bearer sk-local")
        #expect(throws: OpenAICompatibleRequestError.invalidSecret) {
            try OpenAICompatibleRequestBuilder.makeRequest(text: "Hello.", config: Self.qwen, secret: "two words")
        }
        #expect(throws: OpenAICompatibleRequestError.noSpeakableContent) {
            try OpenAICompatibleRequestBuilder.makeRequest(text: "……", config: Self.qwen, secret: nil)
        }
    }

    @Test func usageCountsTheCharactersSent() {
        #expect(OpenAICompatibleVoiceConfig.countedCharacters("你好，world.") == 9)
        #expect(CloudVoiceConfig.openAICompatible(Self.qwen).countedPerRequest == 0)
    }

    // MARK: The fingerprint

    @Test func theFingerprintNamesTheServerModelAndVoice() {
        let fingerprint = Self.qwen.fingerprint
        #expect(fingerprint.serviceFamily == "openai-compatible")
        #expect(fingerprint.voice == "vivian")
        #expect(fingerprint.style == "model=qwen3-tts-1.7b|server=s-desktop.example.ts.net:8000/v1")
        #expect(fingerprint.outputFormat == "mp3")
        #expect(!fingerprint.isFixedSpeed)
        // Another server, model or extra field is another voice; the list and the wait are not.
        var other = Self.qwen
        other.baseURL = "http://other:8000/v1"
        #expect(other.fingerprint != fingerprint)
        var extra = Self.qwen
        extra.extraFields = ["language": "Chinese"]
        #expect(extra.fingerprint != fingerprint)
        var same = Self.qwen
        same.voiceChoices = []
        same.responseTimeoutSeconds = 600
        same.maxRequestsAtOnce = 3
        #expect(same.fingerprint == fingerprint)
        // The speed is the rate; a server without speed is a Fixed Speed voice.
        var fast = Self.qwen
        fast.serverRate = "1.25"
        #expect(fast.fingerprint.serverRate == "1.25")
        #expect(fast.fingerprint.ignoringRate == fingerprint)
        var fixed = Self.qwen
        fixed.sendsSpeed = false
        #expect(fixed.fingerprint.isFixedSpeed)
        #expect(!CloudVoiceConfig.takesSpeed(fixed.fingerprint))
        #expect(CloudVoiceConfig.openAICompatible(fixed).withServerRate("1.5").serverRate == nil)
    }

    @Test func azureFixedSpeedIsStillTheColon() {
        #expect(AzureVoiceConfig(region: "westus", voice: "zh-CN-Xiaoxiao:DragonHDLatestNeural").fingerprint.isFixedSpeed)
        #expect(!AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural").fingerprint.isFixedSpeed)
    }

    // MARK: Sizes and limits

    @Test func laterRequestsGoUpToTheAPIsInputLimit() {
        var config = Self.qwen
        #expect(config.maxRequestCharacters == 500)
        #expect(config.maxRequestsAtOnce == 1)
        config = OpenAICompatibleVoiceConfig(baseURL: "http://h/v1", model: "m", voice: "v", maxRequestCharacters: 9_000)
        #expect(config.maxRequestCharacters == 4_096)
        #expect(CloudVoiceConfig.openAICompatible(config).requestSizeRange == 50...4_096)
        #expect(CloudVoiceConfig.azure(AzureVoiceConfig(region: "westus", voice: "v")).requestSizeRange == 50...2_000)
        #expect(OpenAICompatibleVoiceConfig(baseURL: "http://h/v1", model: "m", voice: "v", responseTimeoutSeconds: 1)
            .responseTimeoutSeconds == RetryDefaults.idleTimeoutSeconds)
        #expect(CloudVoiceConfig.openAICompatible(Self.qwen).idleTimeoutSeconds == 300)
    }

    // MARK: The stored row

    @Test func theStoredRowReadsBackAsItWasWritten() throws {
        var config = Self.qwen
        config.usesKey = true
        config.sendsSpeed = false
        config.extraFields = ["language": "Chinese"]
        config.responseTimeoutSeconds = 600
        config.maxRequestCharacters = 2_000
        config.maxRequestsAtOnce = nil
        let json = config.makeStoredJSON(name: "Vivian", id: "id-1")
        #expect(json["_ClassName"] == "HereBookOpenAICompatible")
        #expect(json["requestsAtOnce"] == "none")
        guard case .openAICompatible(let read) = StoredConfigReader.classify(json) else {
            Issue.record("not read as an OpenAI-compatible voice")
            return
        }
        #expect(read == config)
        // Through serialization too.
        let reparsed = try JSONValue.parse(json.serialized())
        #expect(StoredConfigReader.classify(reparsed) == .openAICompatible(config))
        // No key in it: the key is in the Keychain.
        #expect(!String(decoding: json.serialized(), as: UTF8.self).lowercased().contains("sk-"))
    }

    @Test func aLaterVersionOrAMissingVoiceIsUnsupported() {
        var root = Self.qwen.makeStoredJSON(name: "V", id: "i").objectValue ?? [:]
        root["version"] = 2
        guard case .unsupported = StoredConfigReader.classify(.object(root)) else {
            Issue.record("a later version was read")
            return
        }
        root["version"] = 1
        root["voice"] = ""
        guard case .unsupported = StoredConfigReader.classify(.object(root)) else {
            Issue.record("a row without a voice was read")
            return
        }
    }

    // MARK: The frozen settings of a download

    @Test func anAzureVoiceIsEncodedAsItAlwaysWas() throws {
        let azure = AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural", serverRate: "1.25")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let wrapped = try encoder.encode(CloudVoiceConfig.azure(azure))
        #expect(wrapped == (try encoder.encode(azure)))
        #expect(try JSONDecoder().decode(CloudVoiceConfig.self, from: encoder.encode(azure)) == .azure(azure))
        let openAI = CloudVoiceConfig.openAICompatible(Self.qwen)
        #expect(try JSONDecoder().decode(CloudVoiceConfig.self, from: encoder.encode(openAI)) == openAI)
    }

    @Test func aFrozenVoiceKeepsItsSoundAndTakesTheConnectionOfNow() throws {
        var frozen = Self.qwen
        frozen.voice = "aiden"
        frozen.serverRate = "1.5"
        var current = Self.qwen
        current.responseTimeoutSeconds = 900
        current.maxRequestsAtOnce = 2
        let merged = try #require(CloudVoiceConfig.openAICompatible(current).withFrozenVoice(.openAICompatible(frozen)))
        #expect(merged.openAICompatible?.voice == "aiden")
        #expect(merged.serverRate == "1.5")
        #expect(merged.openAICompatible?.responseTimeoutSeconds == 900)
        #expect(merged.maxRequestsAtOnce == 2)
        // Never across providers.
        #expect(CloudVoiceConfig.azure(AzureVoiceConfig(region: "westus", voice: "v"))
            .withFrozenVoice(.openAICompatible(frozen)) == nil)
    }

    // MARK: The server's lists

    @Test func theListsAreReadInTheirCommonShapes() {
        let models = Data(#"{"object":"list","data":[{"id":"qwen3-tts-1.7b"},{"id":"tts-1"},{"id":"tts-1"}]}"#.utf8)
        #expect(OpenAICompatibleLists.models(models) == ["qwen3-tts-1.7b", "tts-1"])
        #expect(OpenAICompatibleLists.models(Data("<html></html>".utf8)) == nil)
        #expect(OpenAICompatibleLists.voices(Data(#"{"voices":["af_bella","am_adam"]}"#.utf8))?.map(\.name)
            == ["af_bella", "am_adam"])
        let objects = OpenAICompatibleLists.voices(Data(#"[{"id":"v1","name":"Vivian"},{"voice_id":"v2"}]"#.utf8))
        #expect(objects == [.init(name: "v1", display: "Vivian"), .init(name: "v2")])
        #expect(OpenAICompatibleLists.voices(Data(#"{"detail":"Not Found"}"#.utf8)) == nil)
    }
}

/// `CloudVoiceConfig.requestSettings`: what the server judges a request by, besides the
/// key. An edit of it ends a "Voice settings error" (`CloudGate.register`).
@Suite struct RequestSettingsTests {
    static let qwen = CloudVoiceConfig.openAICompatible(OpenAICompatibleVoiceConfigTests.qwen)

    /// The model, the voice, the URL's path and the extra fields are asked differently.
    @Test func whatIsSentIsTheRequestSettings() {
        func edited(_ change: (inout OpenAICompatibleVoiceConfig) -> Void) -> CloudVoiceConfig {
            var config = OpenAICompatibleVoiceConfigTests.qwen
            change(&config)
            return .openAICompatible(config)
        }
        let edits = [
            edited { $0.model = "qwen3-tts-0.6b" },
            edited { $0.voice = "aiden" },
            edited { $0.baseURL = "http://s-desktop.example.ts.net:8000/v2" },
            edited { $0.extraFields = ["language": .string("Chinese")] },
            edited { $0.sendsSpeed = false },
        ]
        for edit in edits { #expect(edit.requestSettings != Self.qwen.requestSettings) }
        var azure = AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural")
        let before = CloudVoiceConfig.azure(azure).requestSettings
        azure.outputFormat = "riff-24khz-16bit-mono-pcm"
        #expect(CloudVoiceConfig.azure(azure).requestSettings != before)
    }

    /// The voice list, the request sizes, the limits, the timeout and the speed are the
    /// app's: an edit of them is no edit of the voice's settings.
    @Test func whatOnlyTheAppReadsIsNot() {
        var config = OpenAICompatibleVoiceConfigTests.qwen
        config.voiceChoices = []
        config.maxRequestCharacters = 1_000
        config.responseTimeoutSeconds = 60
        config.maxRequestsAtOnce = 4
        config.serverRate = "1.5"
        #expect(CloudVoiceConfig.openAICompatible(config).requestSettings == Self.qwen.requestSettings)
        let azure = AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural")
        var other = azure
        other.voiceChoices = [.init(name: "zh-CN-YunxiNeural")]
        other.maxRequestCharacters = 500
        other.limits = .init(requestsPerMinute: 10)
        other.serverRate = "1.2"
        other.legacyRatePercent = 0.7
        #expect(CloudVoiceConfig.azure(other).requestSettings == CloudVoiceConfig.azure(azure).requestSettings)
    }
}
