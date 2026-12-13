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

/// The setup and the editor through the facade (design-2 §7, §8), on the scripted network.
@MainActor @Suite(.serialized) struct AzureSetupTests {
    static let key = "fedcba9876543210fedcba9876543210"
    static let eastAsia = AzureRegionChoice.listed(AzureRegion.region(id: "eastasia")!)

    static func voice(_ name: String) -> AzureVoiceInfo {
        ScriptedOneOff.voices.first { $0.shortName == name }!
    }

    static var xiaoxiao: AzureVoiceInfo { voice("zh-CN-XiaoxiaoMultilingualNeural") }
    static var yunxi: AzureVoiceInfo { voice("zh-CN-YunxiNeural") }
    static var dragon: AzureVoiceInfo { voice("zh-CN-Xiaoxiao:DragonHDLatestNeural") }

    static func draft(_ voice: AzureVoiceInfo = xiaoxiao) -> AzureVoiceConfig {
        AzureVoiceConfig(
            host: eastAsia.host, region: eastAsia.id, voice: voice.shortName,
            voiceChoices: [.init(name: voice.shortName, display: voice.localName)])
    }

    /// The stored config's Azure settings.
    static func azure(of id: String, in rig: ServicesRig) async throws -> AzureVoiceConfig {
        let row = try await rig.database.cloudConfigs.config(id: id)
        return try #require(row.flatMap { StoredConfigShape($0).azure })
    }

    /// Launched with consent and the voice list fetched once (page 1).
    static func launched() async throws -> ServicesRig {
        let rig = ServicesRig()
        try await rig.launch()
        rig.spaceOneOffCall()
        _ = try await rig.services.fetchAzureVoices(region: eastAsia, key: key)
        return rig
    }

    // MARK: The voice list

    @Test func aFetchedListIsCachedForItsHost() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        let found = await rig.services.cachedAzureVoices(host: "eastasia.tts.speech.microsoft.com")
        let cached = try #require(found)
        #expect(cached.voices.map(\.shortName) == ScriptedOneOff.voices.map(\.shortName))
        #expect(cached.defaultVoice(appLocale: "zh-CN")?.shortName == "zh-CN-XiaoxiaoMultilingualNeural")
        #expect(await rig.services.cachedAzureVoices(host: "westus.tts.speech.microsoft.com") == nil)
        #expect(rig.oneOff.sent.first?.kind == .voiceList(host: "eastasia.tts.speech.microsoft.com"))
    }

    @Test func aPortalPageOrAnEmptyListIsAFailureOfItsOwn() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        rig.oneOff.answerVoiceList(OneOffListAnswer(
            response: OneOffResponse(outcome: .complete, status: 200, body: Data("<html>Sign in</html>".utf8))))
        rig.spaceOneOffCall()
        await #expect(throws: CloudCallFailure.blockedNetwork) {
            rig.spaceOneOffCall()
            _ = try await rig.services.fetchAzureVoices(region: Self.eastAsia, key: Self.key)
        }
        rig.oneOff.answerVoiceList(OneOffListAnswer(
            response: OneOffResponse(outcome: .complete, status: 200, body: Data("[]".utf8)), voices: []))
        rig.spaceOneOffCall()
        await #expect(throws: CloudCallFailure.noVoices) {
            rig.spaceOneOffCall()
            _ = try await rig.services.fetchAzureVoices(region: Self.eastAsia, key: Self.key)
        }
        // A key a header can't carry is refused before anything is sent.
        let sent = rig.oneOff.sent.count
        rig.spaceOneOffCall()
        await #expect(throws: CloudCallFailure.invalidKey) {
            rig.spaceOneOffCall()
            _ = try await rig.services.fetchAzureVoices(region: Self.eastAsia, key: "key with spaces")
        }
        rig.spaceOneOffCall()
        await #expect(throws: CloudCallFailure.invalidKey) {
            rig.spaceOneOffCall()
            _ = try await rig.services.fetchAzureVoices(region: Self.eastAsia, key: "  \n")
        }
        #expect(rig.oneOff.sent.count == sent)
    }

    // MARK: Add Voice (design-2 §7.7)

    @Test func addingSavesTheKeyInTheKeychainAndARedactedRowThenPushes() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        let name = "Microsoft Azure 晓晓 多语言"
        let id = try await rig.services.addAzureVoice(AzureVoiceSetup(
            name: "  \(name) ", key: Self.key, config: Self.draft(), firstRequestSize: 120, laterRequestSize: 700,
            tier: .f0))
        await rig.settle()

        #expect(rig.secrets.secrets(for: SecretReference(configID: id))?.primary == Self.key)
        let row = try #require(await rig.database.cloudConfigs.config(id: id))
        #expect(row.storedJSON.serialized().range(of: Data(Self.key.utf8)) == nil)
        #expect(row.keyFingerprint == ConfigSecrets(primary: Self.key).keyFingerprint)
        #expect(row.name == name)
        #expect(row.storedJSON["_TTSName"]?.stringValue == name)
        #expect(row.firstRequestSize == 120)
        #expect(row.requestSize == 700)
        #expect(row.tier == .f0)
        #expect(row.isEnabled)
        // The JSON written is what the stored-row reader reads, with no key header.
        let read = try #require(StoredConfigShape(row).azure)
        #expect(read.voice == "zh-CN-XiaoxiaoMultilingualNeural")
        #expect(read.host == "eastasia.tts.speech.microsoft.com")
        #expect(row.storedJSON["_TTSConfigID"]?.stringValue == id)
        let headers = try #require(row.storedJSON["ttsHandles"]?.arrayValue?.first?["httpConfigs"]?["headers"]?.objectValue)
        #expect(Set(headers.keys) == ["Content-Type", "X-Microsoft-OutputFormat", "User-Agent"])
        // Pushed with its sizes, and listed.
        #expect(rig.services.pushedConfigs?.contains { $0.id == id && $0.requestSize == 700 } == true)
        var configs = rig.services.configs().makeAsyncIterator()
        let listed = await configs.next()
        let summary = try #require(listed?.first { $0.id == id })
        #expect(summary.firstRequestSize == 120)
        #expect(summary.effectiveRequestSize == 120)
        #expect(summary.requestSize == 700)
        #expect(summary.requestSizeSource == .user)
        #expect(summary.keyID == String(ConfigSecrets(primary: Self.key).keyFingerprint!.prefix(4)).uppercased())
        #expect(summary.keyID?.count == 4)
        #expect(summary.azure?.voiceChoices.first?.display == "晓晓 多语言")
        #expect(rig.oneOff.sent.count == 1, "Add sends nothing")
    }

    @Test func anEmptyNameOrKeyIsRefused() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        rig.spaceOneOffCall()
        await #expect(throws: ConfigSaveFailure.emptyName) {
            _ = try await rig.services.addAzureVoice(AzureVoiceSetup(name: " ", key: Self.key, config: Self.draft()))
        }
        rig.spaceOneOffCall()
        await #expect(throws: ConfigSaveFailure.invalidKey) {
            _ = try await rig.services.addAzureVoice(AzureVoiceSetup(name: "A", key: " ", config: Self.draft()))
        }
        #expect(try await rig.database.cloudConfigs.all().isEmpty)
    }

    // MARK: The editor (design-2 §8.2)

    @Test func anEditKeepsTheKeyTheSuccessAndTheUsersColumns() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        let id = try await rig.services.addAzureVoice(AzureVoiceSetup(
            name: "Voice", key: Self.key, config: Self.draft(), firstRequestSize: 80, laterRequestSize: 600))
        try await rig.database.cloudConfigs.markSucceeded(id: id)
        let before = try #require(await rig.database.cloudConfigs.config(id: id))

        let result = try await rig.services.updateAzureVoice(id: id, .pitch(percent: 10))
        #expect(result.affectsAudio)
        #expect(!result.optionsReset)
        var row = try #require(await rig.database.cloudConfigs.config(id: id))
        #expect(row.keyFingerprint == before.keyFingerprint)
        #expect(row.hasSucceededBefore)
        #expect(row.firstRequestSize == 80)
        #expect(row.requestSize == 600)
        #expect(rig.secrets.secrets(for: SecretReference(configID: id))?.primary == Self.key)
        #expect(StoredConfigShape(row).azure?.pitch == "+10%")
        #expect(row.storedJSON.serialized().range(of: Data(Self.key.utf8)) == nil)
        #expect(rig.services.pushedConfigs?.first { $0.id == id }?.azure?.pitch == "+10%")

        // A rename writes both places and makes no new audio.
        let renamed = try await rig.services.updateAzureVoice(id: id, .name(" Narrator "))
        #expect(!renamed.affectsAudio)
        row = try #require(await rig.database.cloudConfigs.config(id: id))
        #expect(row.name == "Narrator")
        #expect(row.storedJSON["_TTSName"]?.stringValue == "Narrator")
        #expect(StoredConfigShape(row).azure?.pitch == "+10%")

        rig.spaceOneOffCall()
        await #expect(throws: ConfigSaveFailure.invalidPitch) {
            try await rig.services.updateAzureVoice(id: id, .pitch(percent: 55))
        }
        rig.spaceOneOffCall()
        await #expect(throws: ConfigSaveFailure.emptyName) {
            try await rig.services.updateAzureVoice(id: id, .name("  "))
        }
        rig.spaceOneOffCall()
        await #expect(throws: ConfigSaveFailure.notFound) {
            try await rig.services.updateAzureVoice(id: "nope", .pitch(percent: 0))
        }
    }

    @Test func anotherVoiceResetsWhatItLacks() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        var draft = Self.draft()
        draft.style = "cheerful"
        draft.styleDegree = "1.5"
        draft.speakingLanguage = "en-US"
        draft.pitch = "+10%"
        let id = try await rig.services.addAzureVoice(AzureVoiceSetup(name: "Voice", key: Self.key, config: draft))
        let first = try await Self.azure(of: id, in: rig)

        // The Dragon HD voice has "cheerful" but no second language, and is Fixed Speed.
        var result = try await rig.services.updateAzureVoice(id: id, .voice(Self.dragon, display: "Dragon"))
        #expect(result.optionsReset)
        #expect(result.affectsAudio)
        #expect(result.earlierVoice == first.fingerprint.ignoringRate)
        var azure = try await Self.azure(of: id, in: rig)
        #expect(azure.voice == Self.dragon.shortName)
        #expect(azure.voiceChoices == [.init(name: Self.dragon.shortName, display: "Dragon")])
        #expect(azure.style == "cheerful")
        #expect(azure.styleDegree == "1.5")
        #expect(azure.speakingLanguage == nil)
        #expect(azure.pitch == nil)

        // Yunxi has no "cheerful": the style and its strength go; its roles are offered.
        result = try await rig.services.updateAzureVoice(id: id, .voice(Self.yunxi, display: "云希"))
        #expect(result.optionsReset)
        azure = try await Self.azure(of: id, in: rig)
        #expect(azure.style == nil)
        #expect(azure.styleDegree == nil)
        try await rig.services.updateAzureVoice(id: id, .role("Narrator"))
        try await rig.services.updateAzureVoice(id: id, .styleDegree(1.26))
        try await rig.services.updateAzureVoice(id: id, .style("narration-relaxed"))
        try await rig.services.updateAzureVoice(id: id, .styleDegree(1.26))
        try await rig.services.updateAzureVoice(id: id, .outputFormat("audio-24khz-96kbitrate-mono-mp3"))
        azure = try await Self.azure(of: id, in: rig)
        #expect(azure.role == "Narrator")
        #expect(azure.style == "narration-relaxed")
        #expect(azure.styleDegree == "1.3")
        #expect(azure.outputFormat == "audio-24khz-96kbitrate-mono-mp3")
        #expect(azure.fingerprint.style == "narration-relaxed|degree=1.3|role=Narrator")

        // A voice the region's cached list doesn't have is refused.
        var stranger = Self.yunxi
        stranger.shortName = "zh-CN-NobodyNeural"
        rig.spaceOneOffCall()
        await #expect(throws: ConfigSaveFailure.voiceNotListed) {
            try await rig.services.updateAzureVoice(id: id, .voice(stranger, display: "?"))
        }
    }

    /// The editor's draft (decision 46): every field in one save, one revision for the
    /// coordinator, the key and the success kept.
    @Test func aDraftIsSavedAtOnce() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        var draft = Self.draft()
        draft.style = "cheerful"
        let id = try await rig.services.addAzureVoice(AzureVoiceSetup(name: "Voice", key: Self.key, config: draft))
        try await rig.database.cloudConfigs.markSucceeded(id: id)
        let first = try await Self.azure(of: id, in: rig)
        let before = try #require(await rig.database.cloudConfigs.config(id: id))
        #expect(rig.services.configRevision == 0)

        let changes = AzureVoiceChanges(
            edits: [
                .voice(Self.yunxi, display: "云希"), .name(" Narrator "), .pitch(percent: 10), .role("Narrator"),
                .style("narration-relaxed"), .styleDegree(1.5), .outputFormat("audio-24khz-96kbitrate-mono-mp3"),
            ],
            requestSize: 600, firstRequestSize: 80, tier: .s0, isEnabled: false)
        #expect(!changes.isEmpty)
        let result = try await rig.services.saveAzureVoice(id: id, changes)
        #expect(result.affectsAudio)
        #expect(result.optionsReset, "Yunxi has no cheerful")
        #expect(result.earlierVoice == first.fingerprint.ignoringRate)
        // One retune for the whole draft.
        #expect(rig.services.configRevision == 1)

        let row = try #require(await rig.database.cloudConfigs.config(id: id))
        #expect(row.name == "Narrator")
        #expect(row.storedJSON["_TTSName"]?.stringValue == "Narrator")
        #expect(row.requestSize == 600)
        #expect(row.firstRequestSize == 80)
        #expect(row.tier == .s0)
        #expect(!row.isEnabled)
        #expect(row.keyFingerprint == before.keyFingerprint)
        #expect(row.hasSucceededBefore)
        #expect(rig.secrets.secrets(for: SecretReference(configID: id))?.primary == Self.key)
        let azure = try await Self.azure(of: id, in: rig)
        #expect(azure.voice == Self.yunxi.shortName)
        #expect(azure.pitch == "+10%")
        #expect(azure.role == "Narrator")
        #expect(azure.style == "narration-relaxed")
        #expect(azure.styleDegree == "1.5")
        #expect(azure.outputFormat == "audio-24khz-96kbitrate-mono-mp3")
        #expect(rig.services.pushedConfigs?.first { $0.id == id }?.azure?.pitch == "+10%")
        #expect(rig.services.pushedRevision == 1)

        // Only columns: no new audio, no revision.
        let columns = try await rig.services.saveAzureVoice(id: id, AzureVoiceChanges(requestSize: 400, isEnabled: true))
        #expect(!columns.affectsAudio)
        #expect(rig.services.configRevision == 1)
        let saved = try #require(await rig.database.cloudConfigs.config(id: id))
        #expect(saved.requestSize == 400)
        #expect(saved.isEnabled)
        #expect(saved.firstRequestSize == 80)

        // One refused change saves none of the others.
        rig.spaceOneOffCall()
        await #expect(throws: ConfigSaveFailure.invalidPitch) {
            try await rig.services.saveAzureVoice(
                id: id, AzureVoiceChanges(edits: [.name("Other"), .pitch(percent: 55)], requestSize: 200, tier: .f0))
        }
        let unchanged = try #require(await rig.database.cloudConfigs.config(id: id))
        #expect(unchanged == saved)
        #expect(rig.services.configRevision == 1)
    }

    /// Another config on the same voice keeps the earlier audio in use: no row to offer.
    @Test func earlierAudioIsOfferedOnlyWhenNoConfigUsesItsVoice() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        let first = try await rig.services.addAzureVoice(AzureVoiceSetup(name: "A", key: Self.key, config: Self.draft()))
        _ = try await rig.services.addAzureVoice(AzureVoiceSetup(name: "B", key: Self.key, config: Self.draft()))
        let result = try await rig.services.updateAzureVoice(id: first, .voice(Self.yunxi, display: "云希"))
        #expect(result.affectsAudio)
        #expect(result.earlierVoice == nil)
        #expect(try await rig.services.audioSize(ofVoices: [Self.draft().fingerprint]) == .nothing)
    }

    // MARK: Play Sample (design-2 §7.5)

    @Test func sampleFollowsVoiceAndSpeakingLanguage() throws {
        let voice = AzureVoiceInfo(shortName: "it-IT-Test", locale: "it-IT", secondaryLocales: ["en-US", "zh-TW"])
        #expect(SampleRequest.text(for: voice)?.hasPrefix("Ciao") == true)
        #expect(SampleRequest.text(for: voice, speakingLanguage: "en-US") == SampleRequest.text(forLanguage: "en"))
        #expect(SampleRequest.text(for: voice, speakingLanguage: "zh-TW")?.contains("聲音") == true)
        #expect(SampleRequest.text(for: voice, speakingLanguage: "xx-XX") == nil)
        #expect(SampleRequest.text(for: Self.xiaoxiao) == SampleRequest.text(forLanguage: "zh"))
    }

    @Test func samplesCoverTheSavedAzureCatalogWhenPresent() throws {
        let url = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Spikes/azure-measure/out/C-voices-full.json")
        guard let data = try? Data(contentsOf: url) else { return }
        let voices = try AzureVoiceInfo.decodeList(data)
        let locales = Set(voices.flatMap(\.speakingLanguages))
        for locale in locales {
            let voice = AzureVoiceInfo(shortName: "test", locale: locale)
            #expect(SampleRequest.text(for: voice)?.isEmpty == false, "Missing sample for \(locale)")
        }
    }

    /// The sample is spoken at the request's speed: the voice editor's draft speed
    /// (requests-6 decision 49); 1× by default, as in the setup.
    @Test func aSampleIsOneRequestAtTheRequestsSpeedDecodedAndAudible() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        let text = try #require(SampleRequest.text(for: Self.xiaoxiao))
        #expect(text == "你好，我会用这个声音为你朗读。")
        #expect(SampleRequest(config: Self.draft(), text: text, key: .unsaved(Self.key)).speed == 1)
        let request = SampleRequest(config: Self.draft(), text: text, key: .unsaved(Self.key), speed: 1.5)
        let counted = rig.services.sampleCountedCharacters(request)
        var atSpeed = Self.draft()
        atSpeed.serverRate = "1.50"
        #expect(counted == BillableCounter.count(text: text, config: atSpeed))

        rig.spaceOneOffCall()
        let audio = try await rig.services.playSample(request)
        #expect(audio.duration > 1)
        #expect(audio.countedCharacters == counted)
        #expect(rig.oneOff.sent.last?.kind == .sample(text: text, voice: Self.xiaoxiao.shortName, serverRate: "1.50"))
        #expect(rig.oneOff.sent.count == 2)

        // A Fixed Speed voice is asked at 1×.
        rig.spaceOneOffCall()
        _ = try await rig.services.playSample(
            SampleRequest(config: Self.draft(Self.dragon), text: text, key: .unsaved(Self.key), speed: 1.5))
        #expect(rig.oneOff.sent.last?.kind == .sample(text: text, voice: Self.dragon.shortName, serverRate: nil))
    }

    /// The sample takes a slot of its key's limiter and books its counted characters on
    /// that key's ledger, the one a config on the same key uses (design-2 §7.4 steps 3, 4):
    /// used when audible, lost when not, nothing for an error status.
    @Test func aSampleIsCountedOnItsKeysLedger() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        let id = try await rig.services.addAzureVoice(AzureVoiceSetup(name: "Voice", key: Self.key, config: Self.draft()))
        await rig.settle()
        let fingerprint = try #require(ConfigSecrets(primary: Self.key).keyFingerprint)
        let found = await rig.services.scheduler.ledger(forKey: fingerprint)
        let ledger = try #require(found)
        let text = "你好，我会用这个声音为你朗读。"
        let saved = SampleRequest(config: Self.draft(), text: text, key: .config(id: id))
        let counted = rig.services.sampleCountedCharacters(saved)

        rig.spaceOneOffCall()
        _ = try await rig.services.playSample(saved)
        var totals = await ledger.totals()
        #expect(totals.committed == counted)
        #expect(totals.pending == 0)
        // The typed key of the setup is the same key: the same ledger.
        rig.spaceOneOffCall()
        _ = try await rig.services.playSample(SampleRequest(config: Self.draft(), text: text, key: .unsaved(Self.key)))
        totals = await ledger.totals()
        #expect(totals.committed == 2 * counted)

        rig.oneOff.answerSample(OneOffResponse(outcome: .complete, status: 200, body: Data("not audio".utf8)))
        rig.spaceOneOffCall()
        _ = try? await rig.services.playSample(saved)
        totals = await ledger.totals()
        #expect(totals.lost == counted)
        rig.oneOff.answerSample(OneOffResponse(outcome: .httpStatus(429), status: 429))
        rig.spaceOneOffCall()
        _ = try? await rig.services.playSample(saved)
        totals = await ledger.totals()
        #expect(totals.committed == 2 * counted)
        #expect(totals.lost == counted)
        #expect(totals.pending == 0)
        // A voice list bills nothing.
        rig.spaceOneOffCall()
        _ = try await rig.services.refreshAzureVoices(configID: id)
        #expect(await ledger.totals() == totals)
    }

    @Test func aTwoHundredThatIsNotAudioIsBadAudio() async throws {
        let rig = try await Self.launched()
        defer { rig.removeFiles() }
        rig.oneOff.answerSample(OneOffResponse(
            outcome: .complete, status: 200, contentType: "audio/mpeg", body: Data("not audio at all".utf8)))
        rig.spaceOneOffCall()
        await #expect(throws: CloudCallFailure.badAudio) {
            rig.spaceOneOffCall()
            _ = try await rig.services.playSample(SampleRequest(config: Self.draft(), text: "你好。", key: .unsaved(Self.key)))
        }
        rig.oneOff.answerSample(OneOffResponse(outcome: .httpStatus(401), status: 401))
        rig.spaceOneOffCall()
        await #expect(throws: CloudCallFailure.keyRejected(regionID: "eastasia")) {
            rig.spaceOneOffCall()
            _ = try await rig.services.playSample(SampleRequest(config: Self.draft(), text: "你好。", key: .unsaved(Self.key)))
        }
    }

    /// Under the stub nothing is sent: the on-device voice speaks the sample, and a voice
    /// added with the made-up key is saved turned off.
    @Test func theStubSendsNothing() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        rig.services.installOneOffStub(.ok(voices: ScriptedOneOff.voices))
        rig.spaceOneOffCall()
        let catalog = try await rig.services.fetchAzureVoices(region: Self.eastAsia, key: Self.key)
        #expect(catalog.voices.count == ScriptedOneOff.voices.count)
        rig.spaceOneOffCall()
        let audio = try await rig.services.playSample(SampleRequest(config: Self.draft(), text: "你好。", key: .unsaved(Self.key)))
        #expect(audio.samples.count == 3 * ScriptedLocalVoices.samplesPerCharacter)
        #expect(rig.voices.renders == ["你好。"])
        let id = try await rig.services.addAzureVoice(AzureVoiceSetup(name: "Stub", key: Self.key, config: Self.draft()))
        #expect(try await rig.database.cloudConfigs.config(id: id)?.isEnabled == false)

        rig.services.installOneOffStub(.unauthorized)
        rig.spaceOneOffCall()
        await #expect(throws: CloudCallFailure.keyRejected(regionID: "eastasia")) {
            rig.spaceOneOffCall()
            _ = try await rig.services.fetchAzureVoices(region: Self.eastAsia, key: Self.key)
        }
        rig.services.installOneOffStub(.dns)
        rig.spaceOneOffCall()
        await #expect(throws: CloudCallFailure.noSuchRegion(regionID: "nosuchregion")) {
            rig.spaceOneOffCall()
            _ = try await rig.services.fetchAzureVoices(region: .other(id: "nosuchregion"), key: Self.key)
        }
        rig.spaceOneOffCall()
        await #expect(throws: CloudCallFailure.cannotReach) {
            rig.spaceOneOffCall()
            _ = try await rig.services.fetchAzureVoices(region: Self.eastAsia, key: Self.key)
        }
        rig.services.installOneOffStub(.offline)
        rig.spaceOneOffCall()
        await #expect(throws: CloudCallFailure.offline) {
            rig.spaceOneOffCall()
            _ = try await rig.services.fetchAzureVoices(region: .other(id: "nosuchregion"), key: Self.key)
        }
        rig.services.installOneOffStub(.busy)
        rig.spaceOneOffCall()
        await #expect(throws: CloudCallFailure.busy) {
            rig.spaceOneOffCall()
            _ = try await rig.services.playSample(SampleRequest(config: Self.draft(), text: "你好。", key: .unsaved(Self.key)))
        }
        rig.services.installOneOffStub(.nonJSON)
        rig.spaceOneOffCall()
        await #expect(throws: CloudCallFailure.blockedNetwork) {
            rig.spaceOneOffCall()
            _ = try await rig.services.fetchAzureVoices(region: Self.eastAsia, key: Self.key)
        }
        #expect(rig.oneOff.sent.isEmpty)
        #expect(rig.services.oneOffRequestsSent == 0)
    }
}

/// A voice an earlier build imported keeps whatever its row holds: a pitch or a style
/// strength that is not a usable number reads as none, and never traps.
@Suite struct AzureStoredValueTests {
    @Test func aPitchThatIsNoPercentageReadsAsAnotherForm() {
        #expect(AzurePitch.percent(of: "+10%") == 10)
        #expect(AzurePitch.percent(of: "-5%") == -5)
        #expect(AzurePitch.percent(of: nil) == 0)
        for text in ["inf%", "nan%", "1e400%", "-1e300%", "+20Hz"] {
            #expect(AzurePitch.percent(of: text) == nil)
        }
    }

    @Test func aStyleStrengthThatIsNoNumberReadsAsNone() {
        #expect(AzureStyleDegree.value(of: "1.5") == 1.5)
        #expect(AzureStyleDegree.value(of: "inf") == nil)
        #expect(AzureStyleDegree.value(of: "nan") == nil)
        #expect(AzureStyleDegree.text(1.5) == "1.5")
        #expect(AzureStyleDegree.text(.infinity) == "1.0")
        #expect(AzureStyleDegree.text(.nan) == "1.0")
    }
}
