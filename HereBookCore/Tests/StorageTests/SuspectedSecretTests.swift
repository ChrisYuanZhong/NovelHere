import Foundation
import ListeningContracts
import Testing
import TTSConfig
@testable import Storage

/// Storage's own search for secrets in a config (PLAN 5.2, 11): what it takes out, what it
/// leaves, and what the repository does with a config in which it finds something.
@Suite struct SuspectedSecretTests {
    static let marker = StoredCloudConfig.removedSecretMarker
    /// A made-up password: no digits in a row, nothing key-shaped. Found only by its name.
    static let password = "hunter-two"

    struct Case: Sendable, CustomTestStringConvertible {
        var name: String
        var given: JSONValue
        var expected: JSONValue

        var testDescription: String { name }
    }

    static let takenOut: [Case] = [
        Case(
            name: "a key-shaped run in a URL path",
            given: ["url": .string("https://api.example.com/v1/\(Sample.keyShapedText)/synthesize")],
            expected: ["url": .string("https://api.example.com/v1/\(marker)/synthesize")]),
        Case(
            name: "a key written with separators goes as a whole",
            given: ["note": .string("Bearer sk-live_\(Sample.keyShapedText)-tail.")],
            expected: ["note": .string("Bearer \(marker).")]),
        Case(
            name: "exactly twenty letters and digits",
            given: ["voice": "abcdefghij1234567890", "other": "abcdefghij123456789"],
            expected: ["voice": .string(marker), "other": "abcdefghij123456789"]),
        Case(
            name: "a string under a secret-looking name, anywhere",
            given: ["ttsHandles": [["httpConfigs": ["body": ["api_key": .string(password)]]]], "apiKey": .string(password)],
            expected: ["ttsHandles": [["httpConfigs": ["body": ["api_key": .string(marker)]]]], "apiKey": .string(marker)]),
        Case(
            name: "every string below a secret-looking name, and nothing that is not a string",
            given: ["session": ["id": .string(password), "ttl": 3_600, "keep": true, "tags": [.string(password), "a"]]],
            expected: ["session": ["id": .string(marker), "ttl": 3_600, "keep": true, "tags": [.string(marker), "a"]]]),
        Case(
            name: "a form body",
            given: ["body": .string("password=\(password)&text=%@&lang=zh")],
            expected: ["body": .string("password=\(marker)&text=%@&lang=zh")]),
        Case(
            name: "a query on an address without a scheme",
            given: ["url": .string("/v1/tts?api_key=\(password)&text=%@")],
            expected: ["url": .string("/v1/tts?api_key=\(marker)&text=%@")]),
        Case(
            name: "a body template that is JSON",
            given: ["params": ["body": .string("{\"password\":\"\(password)\",\"text\":\"%@\"}")]],
            expected: ["params": ["body": .string("{\"password\":\"\(marker)\",\"text\":\"%@\"}")]]),
        Case(
            name: "a body template that is JSON but for its placeholders",
            given: ["params": ["body": .string("{\"password\" : \"\(password)\", \"speed\": %d, \"text\": \"%@\"}")]],
            expected: ["params": ["body": .string("{\"password\" : \"\(marker)\", \"speed\": %d, \"text\": \"%@\"}")]]),
        Case(
            name: "a key-shaped run inside a body template that is JSON",
            given: ["params": ["body": .string("{\"input\":{\"id\":\"\(Sample.keyShapedText)\"},\"text\":\"%@\"}")]],
            expected: ["params": ["body": .string("{\"input\":{\"id\":\"\(marker)\"},\"text\":\"%@\"}")]]),
    ]

    static let left: [Case] = [
        "switches and counts under secret-looking names": [
            "useCookies": "1", "httpConfigs": ["useCookies": 1], "loginCookie": "", "needToken": "false",
            "tokenLimit": 4_096,
        ],
        "an address under a secret-looking name": ["tokenUrl": "https://example.com/oauth/token"],
        "placeholders of the importer": [
            "headers": ["ocp-apim-subscription-key": .string(SecretRedaction.placeholder)],
            "apiKey": .string(SecretRedaction.placeholder(2)),
            "url": .string("https://example.com/tts?key=\(SecretRedaction.placeholder(1))#top"),
        ],
        "what was taken out before": ["apiKey": .string(marker), "body": .string("password=\(marker)&text=%@")],
        "names of voices and formats": [
            "voice": "zh-CN-XiaoxiaoMultilingualNeural", "format": "audio-24khz-48kbitrate-mono-mp3",
            "agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 27_0 like Mac OS X) AppleWebKit/605.1.15",
        ],
        "an SSML template and a script": [
            "text": [
                "@dyn:\np=def:&|\\< @=>;\ntxt=keyword.jxd_executeRegexRules:p;",
                "<speak version=\"1.0\" xmlns=\"http://www.w3.org/2001/10/synthesis\" xml:lang=\"zh-CN\"><voice name=\"zh-CN-XiaoxiaoNeural\">%@content&</voice></speak>",
            ],
        ],
        "a body template that is JSON and holds no secret, as it was written": [
            "body": " { \"text\" : \"%@\", \"speed\" : 1.0 } ",
        ],
        "a template that is not quite JSON and holds no secret": [
            "body": "{\"text\": \"%@\", \"speed\": %d, \"useToken\": \"false\", \"tokenUrl\": \"https://example.com/t\"}",
        ],
    ].map { Case(name: $0.key, given: $0.value, expected: $0.value) }.sorted { $0.name < $1.name }

    @Test(arguments: takenOut + left)
    func whatIsTakenOutAndWhatIsLeft(_ example: Case) {
        let result = SuspectedSecrets.removed(from: example.given, known: [])
        #expect(result == example.expected)
        // Doing it again changes nothing, and the importer's redaction has nothing to add:
        // the result is what the repository accepts.
        #expect(SuspectedSecrets.removed(from: result, known: []) == result)
        #expect(SecretRedaction.redacted(result) == result)
    }

    /// An export of the shape real files have: an id that is a ULID (26 letters and digits,
    /// the shape of a key), `useCookies`, a sanitizer script, a made-up key in the header.
    static let exportedFile = """
        {"loginUrl":"","retryCount":"","maxWordCount":"700","ttsConfigGroup":"Azure","_ClassName":"JxdAdvCustomTTS",
        "ratePercent":0.66,"_TTSConfigID":"01K7ZZ4S2NJ15D0BCJK1X6EH7N","httpConfigs":{"useCookies":1,"headers":{}},
        "ttsHandles":[{"requestByWebView":0,"processType":1,"maxPageCount":1,"method":0,"nextPageParams":{},
        "parser":{"playData":"ResponseData"},"url":"https://westus.tts.speech.microsoft.com/cognitiveservices/v1",
        "params":{"text":["@dyn:\\np=def:&|\\\\< @=>;\\ntxt=keyword.jxd_executeRegexRules:p;",
        "<speak version=\\"1.0\\" xmlns=\\"http://www.w3.org/2001/10/synthesis\\" xml:lang=\\"zh-CN\\"><voice name=\\"zh-CN-XiaoxiaoMultilingualNeural\\">%@content&</voice></speak>"]},
        "httpConfigs":{"useCookies":1,"customFormatParams":"params[text]","headers":{"User-Agent":"AiyueTTS",
        "Content-Type":"application/ssml+xml","X-Microsoft-OutputFormat":"audio-24khz-48kbitrate-mono-mp3",
        "ocp-apim-subscription-key":"\(CloudConfigTests.madeUpKey)"}}}],"_TTSName":"Azure 晓晓"}
        """

    @Test func aConfigOfTheAzureShapeIsStoredExactlyAsImported() async throws {
        let (database, _) = try makeDatabase()
        let imported = try #require(try TTSConfigImporter.importConfigs(from: Data(Self.exportedFile.utf8)).first)
        #expect(imported.azure != nil)
        #expect(imported.id == "01K7ZZ4S2NJ15D0BCJK1X6EH7N")
        let config = StoredCloudConfig(imported, keyFingerprint: imported.secrets.keyFingerprint)
        #expect(config.removingSuspectedSecrets(knownSecrets: imported.secrets) == config)

        try await database.cloudConfigs.insert(config, knownSecrets: imported.secrets)
        let stored = try #require(try await database.cloudConfigs.config(id: imported.id))
        #expect(stored == config)
        #expect(stored.storedJSON["_TTSConfigID"] == "01K7ZZ4S2NJ15D0BCJK1X6EH7N")
        #expect(TTSConfigImporter.classify(stored.storedJSON) == imported.kind)
    }

    /// The configs of the review, as the importer hands them over now: the key is in their
    /// secrets (the Keychain item), the JSON holds a placeholder, the repository has
    /// nothing to refuse, and an export puts the key back.
    @Test(arguments: ReviewRegressionTests.secretPlaces.indices)
    func theImporterMovesTheReviewsKeysIntoTheSecrets(_ place: Int) async throws {
        let (database, _) = try makeDatabase()
        let file = ReviewRegressionTests.secretPlaces[place].file
        let imported = TTSConfigImporter.importConfig(from: file)
        let config = StoredCloudConfig(imported, keyFingerprint: nil)
        let secretTexts = imported.extraSecrets.compactMap(\.stringValue)
        #expect(secretTexts.contains { $0.contains(Sample.keyShapedText) })

        try await database.cloudConfigs.insert(config, knownSecrets: imported.secrets)
        let stored = try #require(try await database.cloudConfigs.config(id: "c"))
        #expect(stored == config)
        #expect(!String(decoding: stored.storedJSON.serialized(), as: UTF8.self).contains(Sample.keyShapedText))
        #expect(TTSConfigExporter.exportObject(storedJSON: stored.storedJSON, secrets: imported.secrets) == file)
    }

    /// The same configs as an importer that missed the key would hand them over: refused,
    /// stored once the suspected secret is taken out, and then without the key and with
    /// everything else.
    @Test(arguments: ReviewRegressionTests.secretPlaces.indices)
    func aRefusedConfigCanBeStoredWithoutItsSuspectedSecret(_ place: Int) async throws {
        let (database, _) = try makeDatabase()
        let config = StoredCloudConfig(id: "c", name: "n", storedJSON: ReviewRegressionTests.secretPlaces[place].file)
        await #expect(throws: StorageError.unredactedSecret) {
            try await database.cloudConfigs.insert(config)
        }
        #expect(try database.rowCount("ttsConfig") == 0)

        let cleaned = config.removingSuspectedSecrets()
        try await database.cloudConfigs.insert(cleaned)
        let stored = try #require(try await database.cloudConfigs.config(id: "c"))
        #expect(stored == cleaned)
        #expect(stored.storedJSON["_ClassName"] == "JxdAdvCustomTTS")
        let text = String(decoding: stored.storedJSON.serialized(), as: UTF8.self)
        #expect(text.contains(Self.marker))
        #expect(!text.contains(Sample.keyShapedText))

        // An edit cannot bring it back either.
        await #expect(throws: StorageError.unredactedSecret) {
            try await database.cloudConfigs.update(config)
        }
        #expect(try await database.cloudConfigs.config(id: "c") == cleaned)
    }

    /// A secret without a telling shape or name is found only when the caller says what
    /// it is: the secrets the import took out, on their way to the Keychain.
    @Test func aSecretTheCallerNamesIsRefusedWhereverItOccurs() async throws {
        let (database, _) = try makeDatabase()
        let secrets = ConfigSecrets(primary: " \(Self.password) ", others: [["cookie": "second-secret"], "abc", 7])
        #expect(SuspectedSecrets.texts(of: secrets) == [Self.password, "second-secret"])

        let inTheNote = StoredCloudConfig(
            id: "c", name: "voice", storedJSON: ["note": .string("the key is \(Self.password)"), "abc": "abc"])
        let inTheName = StoredCloudConfig(id: "c", name: "voice second-secret", storedJSON: ["note": "none"])
        let inTheID = StoredCloudConfig(id: "c-\(Self.password)", name: "voice", storedJSON: ["note": "none"])
        for config in [inTheNote, inTheName, inTheID] {
            await #expect(throws: StorageError.unredactedSecret) {
                try await database.cloudConfigs.insert(config, knownSecrets: secrets)
            }
        }
        #expect(try database.rowCount("ttsConfig") == 0)

        #expect(inTheNote.removingSuspectedSecrets(knownSecrets: secrets).storedJSON
            == ["note": .string("the key is \(Self.marker)"), "abc": "abc"])
        #expect(inTheName.removingSuspectedSecrets(knownSecrets: secrets).name == "voice \(Self.marker)")
        try await database.cloudConfigs.insert(
            inTheNote.removingSuspectedSecrets(knownSecrets: secrets), knownSecrets: secrets)
        try await database.cloudConfigs.update(
            inTheName.removingSuspectedSecrets(knownSecrets: secrets), knownSecrets: secrets)
        #expect(try database.strings("SELECT id || name || json FROM ttsConfig")
            .allSatisfy { !($0 ?? "").contains(Self.password) && !($0 ?? "").contains("second-secret") })

        // An id cannot be changed, so a config whose id holds the secret stays refused.
        let stillRefused = inTheID.removingSuspectedSecrets(knownSecrets: secrets)
        #expect(stillRefused == inTheID)
        await #expect(throws: StorageError.unredactedSecret) {
            try await database.cloudConfigs.insert(stillRefused, knownSecrets: secrets)
        }
    }

    @Test func aKeyShapedRunInTheNameIsRefused() async throws {
        let (database, _) = try makeDatabase()
        var config = CloudConfigTests.imported()
        config.name = "晓晓 \(Sample.keyShapedText)"
        await #expect(throws: StorageError.unredactedSecret) {
            try await database.cloudConfigs.insert(config)
        }
        #expect(config.removingSuspectedSecrets().name == "晓晓 \(Self.marker)")
    }
}
