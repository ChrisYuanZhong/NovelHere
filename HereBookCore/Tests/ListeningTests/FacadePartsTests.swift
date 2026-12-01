import BookLibrary
import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import Storage
import Synchronization
import Testing
import TTSConfig
@testable import Listening
import ListeningScheduler

/// The facade's small parts on their own: the stream combiner, the usage keys, the stored
/// config's shape, the cover in Now Playing.
@Suite struct FacadePartsTests {
    @Test func aCombinedStreamYieldsOnceCompleteAndNotTheSameTwice() async {
        let (first, firstInput) = AsyncStream.makeStream(of: Int.self)
        let (second, secondInput) = AsyncStream.makeStream(of: Int.self)
        let stream = CombinedStream.make(
            Pair(),
            sources: [
                { update in for await value in first { update { $0.a = value } } },
                { update in for await value in second { update { $0.b = value } } },
            ],
            output: { pair in pair.a.flatMap { a in pair.b.map { a + $0 } } })
        let seen = Mutex<[Int]>([])
        let reader = Task {
            for await value in stream {
                seen.withLock { $0.append(value) }
                if value == 12 { return }
            }
        }
        func settle() async {
            for _ in 0..<200 { await Task.yield() }
        }
        firstInput.yield(1)
        await settle()
        // Not complete yet: nothing.
        #expect(seen.withLock { $0 }.isEmpty)
        secondInput.yield(10)
        await settle()
        #expect(seen.withLock { $0 } == [11])
        // The same state again: not yielded.
        firstInput.yield(1)
        await settle()
        firstInput.yield(2)
        await reader.value
        #expect(seen.withLock { $0 } == [11, 12])
    }

    @Test func aReaderThatStopsCancelsTheSources() async {
        let ended = Mutex(false)
        let (source, input) = AsyncStream.makeStream(of: Int.self)
        let stream = CombinedStream.make(
            Pair(),
            sources: [{ update in
                for await value in source { update { $0.a = value } }
                ended.withLock { $0 = true }
            }],
            output: { $0.a })
        let reader = Task {
            for await _ in stream {}
        }
        reader.cancel()
        await reader.value
        for _ in 0..<1_000 where !ended.withLock({ $0 }) { await Task.yield() }
        #expect(ended.withLock { $0 })
        input.finish()
    }

    /// Configs that share a key share a meter; the first reset day in the user's order
    /// decides; a config without a key has none.
    @Test func usageKeysFollowTheKeyFingerprint() {
        let azure = Self.azureJSON
        let configs = [
            StoredCloudConfig(id: "a", name: "a", storedJSON: azure, keyFingerprint: "0123456789abcdef"),
            StoredCloudConfig(id: "none", name: "n", storedJSON: azure),
            StoredCloudConfig(id: "b", name: "b", storedJSON: ["x": 1], usageResetDay: 5, keyFingerprint: "0123456789abcdef"),
            StoredCloudConfig(id: "c", name: "c", storedJSON: azure, usageResetDay: 9, keyFingerprint: "fedcba9876543210"),
        ]
        let keys = UsageKey.keys(of: configs)
        #expect(keys.map(\.fingerprint) == ["0123456789abcdef", "fedcba9876543210"])
        #expect(keys.map(\.resetDay) == [5, 9])
        #expect(keys.first?.voice?.voice == "zh-CN-XiaoxiaoNeural")
    }

    /// A stored config of a shape v1 cannot use still shows its host.
    @Test func anUnsupportedConfigKeepsItsHostAndReason() {
        let stored = StoredCloudConfig(
            id: "x", name: "x",
            storedJSON: ["_ClassName": "JxdAdvCustomTTS", "ttsHandles": [["url": "https://TTS.Example.com/speak"]]])
        let summary = ConfigSummary(stored, link: nil)
        #expect(summary.host == "tts.example.com")
        #expect(summary.unsupportedReason != nil)
        #expect(summary.voice == nil)
        #expect(!summary.hasKey)
    }

    /// The settings show the size a config falls back to without the user's own value: its
    /// own `maxWordCount` when it sets one, else the default.
    @Test func aSummaryNamesTheConfigsOwnRequestSize() throws {
        // The fixture sets maxWordCount 300; the user's value replaces it, the default stays.
        let own = StoredCloudConfig(id: "a", name: "a", storedJSON: Self.azureJSON)
        #expect(ConfigSummary(own, link: nil).requestSize == 300)
        #expect(ConfigSummary(own, link: nil).defaultRequestSize == 300)
        var chosen = own
        chosen.requestSize = 800
        #expect(ConfigSummary(chosen, link: nil).requestSize == 800)
        #expect(ConfigSummary(chosen, link: nil).defaultRequestSize == 300)

        var object = try #require(Self.azureJSON.objectValue)
        object["maxWordCount"] = "600"
        var sized = StoredCloudConfig(id: "b", name: "b", storedJSON: .object(object))
        #expect(ConfigSummary(sized, link: nil).defaultRequestSize == 600)
        sized.requestSize = 150
        #expect(ConfigSummary(sized, link: nil).requestSize == 150)
        #expect(ConfigSummary(sized, link: nil).defaultRequestSize == 600)
        // A config of a shape v1 cannot use has the default.
        let unsupported = StoredCloudConfig(id: "x", name: "x", storedJSON: ["x": 1])
        #expect(ConfigSummary(unsupported, link: nil).defaultRequestSize == RequestSize.defaultCharacters)
    }

    /// A config's shape is worked out once per JSON, and again when its JSON changes.
    @Test func aConfigsShapeFollowsItsJSON() {
        let id = "shape-\(UUID().uuidString)"
        let azure = StoredCloudConfig(id: id, name: "a", storedJSON: Self.azureJSON)
        #expect(StoredConfigShape(azure).azure != nil)
        let other = StoredCloudConfig(id: id, name: "a", storedJSON: ["x": 1])
        #expect(StoredConfigShape(other).azure == nil)
        #expect(StoredConfigShape(other).unsupportedReason != nil)
        #expect(StoredConfigShape(azure).azure != nil)
    }

    /// design-2 §2.1, §8.1: where the later size comes from (the owner's build-1 voice says
    /// 700 in its file), the first size (100 unless set, never above the later one in
    /// use) and the non-secret key ID.
    @Test func aSummaryNamesItsSizesSourcesAndKeyID() throws {
        var object = try #require(Self.azureJSON.objectValue)
        object["maxWordCount"] = "700"
        var imported = StoredCloudConfig(
            id: "a", name: "a", storedJSON: .object(object), keyFingerprint: "3f9a0123456789ab")
        var summary = ConfigSummary(imported, link: nil)
        #expect(summary.requestSize == 700)
        #expect(summary.requestSizeSource == .importedFile)
        #expect(summary.firstRequestSize == FirstRequestSize.defaultCharacters)
        #expect(summary.effectiveRequestSize == 100)
        #expect(summary.keyID == "3F9A")
        #expect(summary.azure?.voice == "zh-CN-XiaoxiaoNeural")

        imported.requestSize = 60
        imported.firstRequestSize = 400
        summary = ConfigSummary(imported, link: nil)
        #expect(summary.requestSizeSource == .user)
        #expect(summary.firstRequestSize == 400)
        #expect(summary.effectiveRequestSize == 60)

        object["maxWordCount"] = nil
        let plain = StoredCloudConfig(id: "b", name: "b", storedJSON: .object(object), firstRequestSize: 1)
        summary = ConfigSummary(plain, link: nil)
        #expect(summary.requestSizeSource == .default)
        #expect(summary.requestSize == RequestSize.defaultCharacters)
        #expect(summary.firstRequestSize == FirstRequestSize.range.lowerBound)
        #expect(summary.keyID == nil)
        #expect(!summary.hasKey)
        #expect(SchedulerConfig(plain).firstRequestSize == FirstRequestSize.range.lowerBound)
    }

    /// A voice is matched at every speed (design-2 §1.8): re-importing a config whose old
    /// template asked for a speed leaves no audio of that voice unused.
    @MainActor @Test func aVoiceLeavesOnlyWhenNoConfigHasItAtAnySpeed() throws {
        let fast = StoredCloudConfig(id: "a", name: "a", storedJSON: try Self.template(rate: "1.20"))
        let plain = try TTSConfigImporter.importConfigs(from: Self.template(rate: nil, id: "a").serialized())
        #expect(StoredConfigShape(fast).azure?.serverRate == "1.20")
        #expect(HereBookServices.voicesLeaving([fast], importing: plain).isEmpty)
        let other = try TTSConfigImporter.importConfigs(
            from: Self.template(rate: nil, id: "a", voice: "zh-CN-YunxiNeural").serialized())
        #expect(HereBookServices.voicesLeaving([fast], importing: other).map(\.voice) == ["zh-CN-XiaoxiaoNeural"])
    }

    /// The fixture's config with another id, voice and a prosody rate in its template.
    static func template(rate: String?, id: String = "a", voice: String = "zh-CN-XiaoxiaoNeural") throws -> JSONValue {
        var text = try String(contentsOf: TestContent.configFile, encoding: .utf8)
        text = text.replacingOccurrences(of: TestContent.configID, with: id)
        text = text.replacingOccurrences(of: "zh-CN-XiaoxiaoNeural", with: voice)
        if let rate {
            text = text.replacingOccurrences(of: "%@content&", with: "<prosody rate=\\\"\(rate)\\\">%@content&</prosody>")
        }
        return try JSONValue.parse(Data(text.utf8))
    }

    /// The coordinator does not know the cover file; the facade's adapter fills it in.
    @Test func nowPlayingGetsTheStoredCover() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hb-cover-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try StorageDatabase(inMemoryWith: ManualDateSource(Date(timeIntervalSince1970: 0)))
        let library = BookLibrary(
            root: root, catalog: database.books, rules: StoredRuleSource(rules: database.replacementRules),
            audio: NoAudio(), dates: ManualDateSource(Date(timeIntervalSince1970: 0)))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("book"), withIntermediateDirectories: true)
        try Data([0xFF, 0xD8, 0xFF]).write(to: root.appendingPathComponent("book/cover.jpg"))
        let recorder = RecordingNowPlaying()
        let adapter = CoverFillingNowPlaying(inner: recorder, library: library)
        let info = NowPlayingInfo(
            bookID: "book", bookTitle: "t", chapterTitle: "c", chapterIndex: 0, chapterCount: 1, elapsedSeconds: 0, rate: 1,
            state: .paused)
        await adapter.publish(info)
        await adapter.publish(NowPlayingInfo(
            bookID: "other", bookTitle: "t", chapterTitle: "c", chapterIndex: 0, chapterCount: 1, elapsedSeconds: 0, rate: 1,
            state: .paused))
        #expect(recorder.infos.map(\.coverImageURL?.lastPathComponent) == ["cover.jpg", nil])
    }

    struct Pair: Sendable {
        var a: Int?
        var b: Int?
    }

    struct NoAudio: BookAudioRemoving {
        func removeAudio(ofBook bookID: String) async throws {}
    }

    static let azureJSON = try! JSONValue.parse(Data(contentsOf: TestContent.configFile))
}
