import CoreModel
import Foundation
import ListeningContracts
import Storage
import Testing
import TTSConfig
@testable import Listening
@testable import ListeningScheduler

/// Rows written by earlier builds keep working as they are (decision 87: no migration). A
/// voice imported from a user-exported config file before decision 25 is stored in that
/// file's shape: its own `@dyn` sanitizer, `maxWordCount` 700 with no `requestSize`, the
/// file's User-Agent, and `{{NOVELHERE_SECRET}}` where the key was; the key itself is a
/// Keychain item. It loads, lists, edits and plays as before, with the same
/// `VoiceFingerprint` (stored audio and downloads are matched by it). A voice added with Add
/// Voice keeps its fingerprint too.
@MainActor @Suite(.serialized, .timeLimit(.minutes(2))) struct LegacyConfigRowTests {
    /// The owner's build-1 voice as the import stored it: `TTSConfigTests/Fixtures/azure-sample.json`
    /// with the key header's value replaced by the placeholder, everything else as in the file.
    static let importedJSON = try! JSONValue.parse(Data(#"""
        {"loginUrl":"","retryCount":"","maxWordCount":"700","ttsConfigGroup":"☁️ Azure","_ClassName":"JxdAdvCustomTTS",
        "ratePercent":0.6600000262260437,"_TTSConfigID":"01K7ZZ4S2NJ15D0BCJK1X6EH7N","httpConfigs":{"useCookies":1,"headers":{}},
        "ttsHandles":[{"requestByWebView":0,"nextPageForGetMedthod":1,"processType":1,"maxPageCount":1,"method":0,
        "nextPageParams":{},"parser":{"playData":"ResponseData"},
        "url":"https://westus.tts.speech.microsoft.com/cognitiveservices/v1",
        "params":{"text":["@dyn:\np=def:&|\\< @=>;\ntxt=keyword.jxd_executeRegexRules:p;",
        "<speak version=\"1.0\" xmlns=\"http://www.w3.org/2001/10/synthesis\" xmlns:mstts=\"https://www.w3.org/2001/mstts\" xml:lang=\"zh-CN\"><voice name=\"zh-CN-XiaoxiaoMultilingualNeural\">%@content&</voice></speak>"]},
        "httpConfigs":{"useCookies":1,"customFormatParams":"params[text]","headers":{"User-Agent":"ExampleTTS",
        "Content-Type":"application/ssml+xml","X-Microsoft-OutputFormat":"audio-24khz-48kbitrate-mono-mp3",
        "ocp-apim-subscription-key":"{{NOVELHERE_SECRET}}"}}}],"_TTSName":"☁️ Azure 晓晓 多语言 Gina"}
        """#.utf8))
    static let importedID = "01K7ZZ4S2NJ15D0BCJK1X6EH7N"
    static let importedName = "☁️ Azure 晓晓 多语言 Gina"
    /// A made-up key of the real keys' shape (32 hex digits).
    static let key = "0123456789abcdef0123456789abcdef"
    /// The speed v5 filled in from the global rate, or the owner set since.
    static let importedSpeed = 1.25

    /// The voice as the current code reads the imported row, recorded before decision 87.
    static let importedFingerprint = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-XiaoxiaoMultilingualNeural", style: nil, pitch: nil,
        outputFormat: "audio-24khz-48kbitrate-mono-mp3", serverRate: "1.25")

    /// The imported row and its Keychain item, stored as the import left them (the key
    /// first, then the row), then the app launched again on them.
    static func launchedWithImportedRow() async throws -> ServicesRig {
        let first = ServicesRig()
        try await first.launch()
        let secrets = ConfigSecrets(primary: key)
        first.secrets.store(secrets, for: SecretReference(configID: importedID))
        try await first.database.cloudConfigs.insert(
            StoredCloudConfig(
                id: importedID, name: importedName, storedJSON: importedJSON, keyFingerprint: secrets.keyFingerprint,
                speed: importedSpeed),
            knownSecrets: secrets)
        let rig = first.relaunched()
        try await rig.launch()
        return rig
    }

    /// Listed as an Azure voice with its file's size (700, "from the imported file"),
    /// usable, its fingerprint as before; it plays, and its requests carry the Keychain key
    /// and the file's User-Agent.
    @Test func anImportedRowLoadsListsAndPlays() async throws {
        let rig = try await Self.launchedWithImportedRow()
        defer { rig.removeFiles() }

        var configs = rig.services.configs().makeAsyncIterator()
        let listed = try #require(await configs.next())
        let summary = try #require(listed.first)
        #expect(listed.count == 1)
        #expect(summary.id == Self.importedID)
        #expect(summary.name == Self.importedName)
        #expect(summary.unsupportedReason == nil)
        #expect(summary.host == "westus.tts.speech.microsoft.com")
        #expect(summary.voice == "zh-CN-XiaoxiaoMultilingualNeural")
        #expect(summary.requestSize == 700)
        #expect(summary.defaultRequestSize == 700)
        #expect(summary.requestSizeSource == .importedFile)
        #expect(summary.firstRequestSize == FirstRequestSize.defaultCharacters)
        #expect(summary.hasKey)
        #expect(summary.keyID == ConfigSummary.keyID(ofFingerprint: ConfigSecrets(primary: Self.key).keyFingerprint))
        #expect(summary.speed == Self.importedSpeed)

        let usable = await rig.services.scheduler.roster.usable
        #expect(usable.map(\.id) == [Self.importedID])
        let scheduled = try #require(await rig.services.scheduler.roster.all.first)
        #expect(scheduled.requestSize == 700)
        #expect(scheduled.firstRequestSize == FirstRequestSize.defaultCharacters)
        #expect(scheduled.keyFingerprint == ConfigSecrets(primary: Self.key).keyFingerprint)
        let azure = try #require(scheduled.azure)
        #expect(azure.atSpeed(Self.importedSpeed).fingerprint == Self.importedFingerprint)
        #expect(azure.userAgent == "ExampleTTS")
        #expect(azure.maxRequestCharacters == 700)

        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        #expect(await rig.run(until: { rig.snapshot.state == .playing }, limit: 5))
        await rig.run(for: 3)
        #expect(rig.snapshot.state == .playing)
        let sent = try #require(rig.cloud.requests.first)
        #expect(sent.request.config.fingerprint == Self.importedFingerprint)
        #expect(sent.request.secret == SecretReference(configID: Self.importedID))
        // What the client sends: the key as the Keychain holds it, the file's User-Agent.
        let stored = try #require(rig.secrets.secrets(for: sent.request.secret)?.primary)
        let urlRequest = try AzureRequestBuilder.makeRequest(
            text: sent.request.text, config: try #require(sent.request.config.azure), secret: stored)
        #expect(urlRequest.value(forHTTPHeaderField: "Ocp-Apim-Subscription-Key") == Self.key)
        #expect(urlRequest.value(forHTTPHeaderField: "User-Agent") == "ExampleTTS")
        #expect(urlRequest.url?.host == "westus.tts.speech.microsoft.com")
        let pieces = try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }
        #expect(!pieces.isEmpty)
        #expect(pieces.allSatisfy { $0.fingerprint == Self.importedFingerprint })
        #expect(try rig.storeProblems() == [])
    }

    /// The voice editor's save of the imported row (a rename) keeps the size it had: the
    /// regenerated JSON still says `maxWordCount` 700 and the column stays empty, so the
    /// note "700, from the imported file" stays and nothing becomes 1,000. The group and
    /// the User-Agent stay, and so does the fingerprint.
    @Test func theEditorsSaveKeepsAnImportedSize() async throws {
        let rig = try await Self.launchedWithImportedRow()
        defer { rig.removeFiles() }
        let result = try await rig.services.saveAzureVoice(
            id: Self.importedID, AzureVoiceChanges(edits: [.name("晓晓 多语言")]))
        #expect(!result.affectsAudio)
        let row = try #require(try await rig.database.cloudConfigs.config(id: Self.importedID))
        #expect(row.name == "晓晓 多语言")
        #expect(row.requestSize == nil)
        #expect(row.storedJSON["maxWordCount"] == "700")
        #expect(row.storedJSON["ttsConfigGroup"] == "☁️ Azure")
        let summary = ConfigSummary(row, link: nil)
        #expect(summary.requestSize == 700)
        #expect(summary.requestSizeSource == .importedFile)
        let azure = try #require(StoredConfigShape(row).azure)
        #expect(azure.userAgent == "ExampleTTS")
        #expect(azure.atSpeed(Self.importedSpeed).fingerprint == Self.importedFingerprint)
        #expect(await rig.services.scheduler.roster.all.first?.requestSize == 700)
    }

    /// The same row with what else an import could have left in it: a numbered
    /// placeholder for a second secret and the marker of a value the user agreed to drop.
    /// Neither is read: the voice is the same.
    @Test func placeholdersAndMarkersInAnImportedRowAreInert() throws {
        var object = try #require(Self.importedJSON.objectValue)
        object["retryCount"] = "{{NOVELHERE_REMOVED}}"
        var step = try #require(object["ttsHandles"]?.arrayValue?.first?.objectValue)
        var configs = try #require(step["httpConfigs"]?.objectValue)
        var headers = try #require(configs["headers"]?.objectValue)
        headers["X-Session-Token"] = "{{NOVELHERE_SECRET:1}}"
        configs["headers"] = .object(headers)
        step["httpConfigs"] = .object(configs)
        object["ttsHandles"] = [.object(step)]
        let plain = StoredCloudConfig(id: "plain", name: Self.importedName, storedJSON: Self.importedJSON)
        let marked = StoredCloudConfig(id: "marked", name: Self.importedName, storedJSON: .object(object))
        let azure = try #require(StoredConfigShape(marked).azure)
        #expect(azure == StoredConfigShape(plain).azure)
        #expect(azure.atSpeed(Self.importedSpeed).fingerprint == Self.importedFingerprint)
    }

    /// PLAN 5.3: an imported row whose output format is not MP3 can't be played while it
    /// arrives: it is listed as 暂不支持, never sent.
    @Test func anImportedRowWithAnotherOutputFormatIsUnsupported() throws {
        var object = try #require(Self.importedJSON.objectValue)
        var step = try #require(object["ttsHandles"]?.arrayValue?.first?.objectValue)
        var configs = try #require(step["httpConfigs"]?.objectValue)
        var headers = try #require(configs["headers"]?.objectValue)
        headers["X-Microsoft-OutputFormat"] = "riff-24khz-16bit-mono-pcm"
        configs["headers"] = .object(headers)
        step["httpConfigs"] = .object(configs)
        object["ttsHandles"] = [.object(step)]
        let shape = StoredConfigShape(StoredCloudConfig(id: "riff", name: Self.importedName, storedJSON: .object(object)))
        #expect(shape.voice == nil)
        #expect(shape.unsupportedReason == .outputFormatNotMP3)
        #expect(StoredConfigShape(StoredCloudConfig(id: "mp3", name: Self.importedName, storedJSON: Self.importedJSON))
            .unsupportedReason == nil)
    }

    // MARK: - Add Voice

    /// A voice with every option, as page 3 adds it.
    static let addedSetup = AzureVoiceSetup(
        name: "晓晓 多语言", key: key,
        config: AzureVoiceConfig(
            host: "eastasia.tts.speech.microsoft.com", region: "eastasia", voice: "zh-CN-XiaoxiaoMultilingualNeural",
            voiceChoices: [.init(name: "zh-CN-XiaoxiaoMultilingualNeural", display: "晓晓 多语言")],
            style: "cheerful", styleDegree: "1.5", role: "Girl", speakingLanguage: "en-US", pitch: "+5%",
            outputFormat: "audio-24khz-96kbitrate-mono-mp3"),
        firstRequestSize: 120, laterRequestSize: 700, tier: .f0)

    /// The voice as the current code reads an Add Voice row back, recorded before
    /// decision 87, at 1× and at 1.5×.
    static let addedFingerprint = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-XiaoxiaoMultilingualNeural",
        style: "cheerful|degree=1.5|role=Girl|lang=en-US", pitch: "+5%",
        outputFormat: "audio-24khz-96kbitrate-mono-mp3", serverRate: nil)
    static let addedFingerprintAt1_5 = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-XiaoxiaoMultilingualNeural",
        style: "cheerful|degree=1.5|role=Girl|lang=en-US", pitch: "+5%",
        outputFormat: "audio-24khz-96kbitrate-mono-mp3", serverRate: "1.50")

    /// An Add Voice row reads back as the voice that was set up, with the fingerprint
    /// the same setup had before.
    @Test func anAddedVoiceKeepsItsFingerprint() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let id = try await rig.services.addAzureVoice(Self.addedSetup)
        await rig.settle()
        let row = try #require(try await rig.database.cloudConfigs.config(id: id))
        let azure = try #require(StoredConfigShape(row).azure)
        #expect(azure.atSpeed(PlaybackRate.normal).fingerprint == Self.addedFingerprint)
        #expect(azure.atSpeed(1.5).fingerprint == Self.addedFingerprintAt1_5)
        #expect(azure.host == "eastasia.tts.speech.microsoft.com")
        #expect(azure.voiceChoices == Self.addedSetup.config.voiceChoices)
        #expect(azure.userAgent == AzureRequestBuilder.defaultUserAgent)
        #expect(azure.maxRequestCharacters == 700)
        #expect(row.requestSize == 700)
        #expect(row.firstRequestSize == 120)
        #expect(row.storedJSON["maxWordCount"] == "700")
        #expect(await rig.services.scheduler.roster.usable.first?.fingerprint == Self.addedFingerprint)
    }
}
