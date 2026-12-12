import AzureTTS
import CoreModel
import Foundation
import ListeningContracts
import Storage
import Testing
import TTSConfig
import TTSControl
@testable import Listening
@testable import ListeningScheduler

/// An OpenAI-compatible server through the facade (decision 96): the server check, Add
/// Voice with and without a key, the editor's save and Play Sample, on the scripted network.
@MainActor @Suite(.serialized) struct OpenAICompatibleSetupTests {
    static let address = "http://tts.example.ts.net:8000/v1/audio/speech"
    static let baseURL = "http://tts.example.ts.net:8000/v1"
    static let key = "sk-local-0123456789"

    static func json(_ text: String, status: Int = 200) -> OneOffResponse {
        OneOffResponse(
            outcome: status < 300 ? .complete : .httpStatus(status), status: status, contentType: "application/json",
            body: status < 300 ? Data(text.utf8) : Data(), errorBody: status < 300 ? Data() : Data(text.utf8))
    }

    static let models = json(#"{"object":"list","data":[{"id":"qwen3-tts-1.7b","object":"model"}]}"#)

    static func draft(voice: String = "vivian") -> OpenAICompatibleVoiceConfig {
        OpenAICompatibleVoiceConfig(
            baseURL: baseURL, model: "qwen3-tts-1.7b", voice: voice,
            voiceChoices: [.init(name: "vivian", display: "Vivian"), .init(name: "aiden", display: "Aiden")])
    }

    static func launched() async throws -> ServicesRig {
        let rig = ServicesRig()
        try await rig.launch()
        rig.spaceOneOffCall()
        return rig
    }

    // MARK: The server check

    /// The server check, with the rig's clock moved on once the model list is answered:
    /// the voice list waits a second behind it on the key's spacing.
    static func check(_ rig: ServicesRig, address: String = address, key: String) async throws -> OpenAICompatibleServerInfo {
        let before = rig.oneOff.sent.count
        let task = Task { @MainActor in
            try await rig.services.checkOpenAICompatibleServer(address: address, key: key)
        }
        var spaced = false
        for _ in 0..<400 where !spaced {
            try await Task.sleep(for: .milliseconds(5))
            if rig.oneOff.sent.count == before + 1 {
                rig.spaceOneOffCall()
                spaced = true
            }
        }
        return try await task.value
    }


    @Test func aKeylessServerIsCheckedWithoutAKey() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        rig.oneOff.answerList("models", Self.models)
        let info = try await Self.check(rig, key: "  ")
        #expect(info.baseURL == Self.baseURL)
        #expect(info.models == ["qwen3-tts-1.7b"])
        #expect(info.voices == nil)   // 404: the server has no voice list
        #expect(rig.oneOff.sent.map(\.kind) == [
            .openAICompatibleList(url: Self.baseURL + "/models"),
            .openAICompatibleList(url: Self.baseURL + "/audio/voices"),
        ])
        #expect(rig.oneOff.sentKeys.isEmpty)
    }

    @Test func aServersVoiceListFillsTheVoices() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        rig.oneOff.answerList("models", Self.models)
        rig.oneOff.answerList("voices", Self.json(#"{"voices":["af_bella","am_adam"]}"#))
        let info = try await Self.check(rig, key: Self.key)
        #expect(info.voices?.map(\.name) == ["af_bella", "am_adam"])
        #expect(rig.oneOff.sentKeys == [Self.key, Self.key])
    }

    @Test func aServerWithoutAModelListIsStillReachable() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        let info = try await Self.check(rig, address: "tts.example.com", key: "")
        #expect(info.baseURL == "https://tts.example.com/v1")
        #expect(info.models == nil)
    }

    @Test func whatTheServerSaysIsItsOwnFailure() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        await #expect(throws: CloudCallFailure.invalidAddress) {
            _ = try await rig.services.checkOpenAICompatibleServer(address: "ftp://host/v1", key: "")
        }
        #expect(rig.oneOff.sent.isEmpty)
        rig.oneOff.answerList("models", Self.json(#"{"error":{"message":"Missing key"}}"#, status: 401))
        await #expect(throws: CloudCallFailure.serverWantsKey) {
            rig.spaceOneOffCall()
            _ = try await rig.services.checkOpenAICompatibleServer(address: Self.address, key: "")
        }
        await #expect(throws: CloudCallFailure.serverKeyRejected) {
            rig.spaceOneOffCall()
            _ = try await rig.services.checkOpenAICompatibleServer(address: Self.address, key: Self.key)
        }
        rig.oneOff.answerList("models", OneOffResponse(
            outcome: .complete, status: 200, contentType: "text/html", body: Data("<html>Sign in</html>".utf8)))
        await #expect(throws: CloudCallFailure.notOpenAICompatible) {
            rig.spaceOneOffCall()
            _ = try await rig.services.checkOpenAICompatibleServer(address: Self.address, key: "")
        }
        await #expect(throws: CloudCallFailure.invalidKey) {
            rig.spaceOneOffCall()
            _ = try await rig.services.checkOpenAICompatibleServer(address: Self.address, key: "two words")
        }
    }

    @Test func theServersOwnWordsAreRead() {
        func message(_ text: String) -> String? { CloudCallFailure.serverMessage(Data(text.utf8)) }
        #expect(message(#"{"error":{"message":"Unknown voice: alloy2","type":"invalid_request_error"}}"#)
            == "Unknown voice: alloy2")
        #expect(message(#"{"detail":"Model not found"}"#) == "Model not found")
        #expect(message(#"{"detail":[{"loc":["body","language"],"msg":"Extra inputs are not permitted"}]}"#)
            == "Extra inputs are not permitted")
        #expect(message("Bad voice") == "Bad voice")
        #expect(message("<html><body>Error</body></html>") == nil)
        #expect(message("") == nil)
        #expect((message(String(repeating: "a", count: 400))?.count ?? 0) == 301)
    }

    /// OpenAI's refusals that aren't a wrong key or a busy server keep their words: a 403
    /// that explains itself and a 429 about the quota. A plain 429 is still busy, and a 401
    /// never shows its words (OpenAI's repeats part of the key).
    @Test func openAIsRefusalsSayWhy() {
        func failure(_ text: String, _ status: Int, sentKey: Bool = true) -> CloudCallFailure? {
            CloudCallFailure.fromOpenAICompatible(Self.json(text, status: status), keyIsUnsaved: true, sentKey: sentKey)
        }
        let region = #"{"error":{"code":"unsupported_country_region_territory","message":"Country, region, or territory not supported","type":"request_forbidden"}}"#
        #expect(failure(region, 403) == .serverRefused(status: 403, message: "Country, region, or territory not supported"))
        #expect(failure(region, 403, sentKey: false) == .serverWantsKey)
        #expect(failure("", 403) == .serverKeyRejected)
        let quota = #"{"error":{"message":"You exceeded your current quota, please check your plan and billing details.","type":"insufficient_quota","code":"insufficient_quota"}}"#
        #expect(failure(quota, 429) == .serverRefused(
            status: 429, message: "You exceeded your current quota, please check your plan and billing details."))
        #expect(failure(#"{"error":{"message":"Rate limit reached for tts-1. Please try again in 20s.","type":"requests"}}"#, 429) == .busy)
        #expect(failure(#"{"error":{"message":"Incorrect API key provided: sk-****abcd."}}"#, 401) == .serverKeyRejected)
    }

    // MARK: Play Sample

    @Test func aKeylessSampleSendsNoKeyAndARefusalSaysWhy() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        let request = SampleRequest(config: Self.draft(), text: "你好。", key: .unsaved(""))
        let sample = try await rig.services.playSample(request)
        #expect(sample.countedCharacters == 3)
        #expect(rig.oneOff.sentKeys.isEmpty)
        rig.oneOff.answerSample(Self.json(
            #"{"detail":[{"msg":"Input should be 'aiden', 'ryan' or 'vivian'"}]}"#, status: 422))
        await #expect(throws: CloudCallFailure.serverRefused(
            status: 422, message: "Input should be 'aiden', 'ryan' or 'vivian'")) {
            rig.spaceOneOffCall()
            _ = try await rig.services.playSample(request)
        }
        rig.oneOff.answerSample(Self.json("{}", status: 401))
        await #expect(throws: CloudCallFailure.serverWantsKey) {
            rig.spaceOneOffCall()
            _ = try await rig.services.playSample(request)
        }
    }

    // MARK: Add Voice

    @Test func aKeylessVoiceHasNoKeychainItemAndTheServersIdentity() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        let id = try await rig.services.addOpenAICompatibleVoice(OpenAICompatibleVoiceSetup(
            name: " Vivian ", key: "", config: Self.draft(), firstRequestSize: 80, laterRequestSize: 3_000,
            requestsPerMinute: 100, monthlyAllowance: .none))
        await rig.settle()
        #expect(rig.secrets.secrets(for: SecretReference(configID: id)) == nil)
        let row = try #require(await rig.database.cloudConfigs.config(id: id))
        #expect(row.name == "Vivian")
        #expect(row.keyFingerprint == OpenAICompatibleVoiceConfig.keylessFingerprint(baseURL: Self.baseURL))
        #expect(row.requestSize == 3_000)
        #expect(row.firstRequestSize == 80)
        #expect(row.requestsPerMinute == 60)
        #expect(row.monthlyAllowance == nil)
        #expect(row.tier == .s0)
        let stored = try #require(StoredConfigShape(row).openAICompatible)
        #expect(!stored.usesKey)
        #expect(stored.voice == "vivian")
        #expect(stored.maxRequestCharacters == 3_000)
        #expect(stored.maxRequestsAtOnce == 1)
        // Listed with no key, pushed, and usable.
        var configs = rig.services.configs().makeAsyncIterator()
        let summary = try #require(await configs.next()?.first { $0.id == id })
        #expect(summary.keyID == nil)
        #expect(!summary.usesKey)
        #expect(summary.monthlyAllowance == nil)
        #expect(summary.requestSize == 3_000)
        #expect(summary.isEditable)
        #expect(summary.openAICompatible?.voiceDisplayName == "Vivian")
        let pushed = try #require(rig.services.pushedConfigs?.first { $0.id == id })
        #expect(pushed.voice?.openAICompatible?.voice == "vivian")
        #expect(pushed.requestSize == 3_000)
        #expect(await rig.services.scheduler.roster.usable.contains { $0.config.id == id })
        #expect(rig.oneOff.sent.isEmpty, "Add sends nothing")
    }

    @Test func aKeylessVoiceKeepsItsIdentityAcrossALaunch() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        let id = try await rig.services.addOpenAICompatibleVoice(
            OpenAICompatibleVoiceSetup(name: "Vivian", key: "", config: Self.draft()))
        await rig.settle()
        let next = rig.relaunched()
        try await next.launch()
        let row = try #require(await next.database.cloudConfigs.config(id: id))
        #expect(row.keyFingerprint == OpenAICompatibleVoiceConfig.keylessFingerprint(baseURL: Self.baseURL))
        #expect(await next.services.scheduler.roster.usable.contains { $0.config.id == id })
    }

    @Test func aKeyGoesToTheKeychainOnly() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        let id = try await rig.services.addOpenAICompatibleVoice(
            OpenAICompatibleVoiceSetup(name: "Vivian", key: " \(Self.key) ", config: Self.draft()))
        await rig.settle()
        #expect(rig.secrets.secrets(for: SecretReference(configID: id))?.primary == Self.key)
        let row = try #require(await rig.database.cloudConfigs.config(id: id))
        #expect(row.keyFingerprint == ConfigSecrets(primary: Self.key).keyFingerprint)
        #expect(row.storedJSON.serialized().range(of: Data(Self.key.utf8)) == nil)
        #expect(StoredConfigShape(row).openAICompatible?.usesKey == true)
        #expect(row.requestSize == OpenAICompatibleVoiceConfig.defaultRequestCharacters)
        #expect(row.monthlyAllowance == ProviderLimitDefaults.monthlyAllowance)
        // A saved voice's sample reads the key from the Keychain.
        rig.spaceOneOffCall()
        let saved = try #require(StoredConfigShape(row).openAICompatible)
        _ = try await rig.services.playSample(SampleRequest(config: saved, text: "Hi.", key: .config(id: id)))
        #expect(rig.oneOff.sentKeys == [Self.key])
    }

    // MARK: The editor

    @Test func anEditOfTheVoiceChangesTheAudioAndTheWaitDoesNot() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        let id = try await rig.services.addOpenAICompatibleVoice(
            OpenAICompatibleVoiceSetup(name: "Vivian", key: "", config: Self.draft()))
        await rig.settle()
        let before = Self.draft().fingerprint

        var waitOnly = Self.draft()
        waitOnly.responseTimeoutSeconds = 600
        waitOnly.maxRequestsAtOnce = 2
        let quiet = try await rig.services.saveOpenAICompatibleVoice(
            id: id, OpenAICompatibleVoiceChanges(config: waitOnly, requestSize: 4_096))
        #expect(!quiet.affectsAudio)
        var row = try #require(await rig.database.cloudConfigs.config(id: id))
        #expect(row.requestSize == 4_096)
        #expect(StoredConfigShape(row).openAICompatible?.responseTimeoutSeconds == 600)
        #expect(StoredConfigShape(row).openAICompatible?.maxRequestsAtOnce == 2)

        // The server and whether it takes a key are kept as saved.
        var aiden = Self.draft(voice: "aiden")
        aiden.baseURL = "http://elsewhere:9000/v1"
        aiden.usesKey = true
        let loud = try await rig.services.saveOpenAICompatibleVoice(
            id: id, OpenAICompatibleVoiceChanges(name: "Aiden", config: aiden, monthlyAllowance: .characters(1_000)))
        #expect(loud.affectsAudio)
        #expect(loud.earlierVoice == before)
        row = try #require(await rig.database.cloudConfigs.config(id: id))
        let saved = try #require(StoredConfigShape(row).openAICompatible)
        #expect(saved.voice == "aiden")
        #expect(saved.baseURL == Self.baseURL)
        #expect(!saved.usesKey)
        #expect(row.name == "Aiden")
        #expect(row.monthlyAllowance == 1_000)
        #expect(row.tier == .unknown)

        await #expect(throws: ConfigSaveFailure.notFound) {
            try await rig.services.saveOpenAICompatibleVoice(id: "missing", OpenAICompatibleVoiceChanges(name: "x"))
        }
    }
}
