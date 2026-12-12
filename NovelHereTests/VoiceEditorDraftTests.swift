import CoreModel
import Foundation
import Listening
import Storage
import Testing
import TTSConfig
import TTSControl
@testable import NovelHere

/// The voice editor's draft (decision 46): every field is a change until the checkmark,
/// the checkmark saves all of them in one write, and Discard Changes writes nothing.
@MainActor struct VoiceEditorDraftTests {
    static let xiaoxiao = AzureVoiceInfo(
        shortName: "zh-CN-XiaoxiaoMultilingualNeural", displayName: "Xiaoxiao Multilingual", locale: "zh-CN",
        styles: ["cheerful", "sad"], roles: ["Girl"], secondaryLocales: ["en-US", "ja-JP"], status: "GA",
        modelSeries: ["Multilingual"])
    static let yunxi = AzureVoiceInfo(
        shortName: "zh-CN-YunxiNeural", displayName: "Yunxi", locale: "zh-CN", styles: ["narration-relaxed"],
        roles: ["Narrator", "Boy"], status: "GA")

    /// A saved voice with something set in every field.
    static func saved(
        name: String = "Narrator", isEnabled: Bool = true, requestSize: Int = 600, firstRequestSize: Int = 80,
        source: RequestSizeSource = .user
    ) -> ConfigSummary {
        let azure = AzureVoiceConfig(
            host: "eastasia.tts.speech.microsoft.com", region: "eastasia", voice: xiaoxiao.shortName,
            voiceChoices: [.init(name: xiaoxiao.shortName, display: "Xiaoxiao Multilingual")],
            style: "cheerful", styleDegree: "1.5", role: "Girl", speakingLanguage: "en-US", pitch: "+10%",
            outputFormat: "audio-24khz-96kbitrate-mono-mp3")
        return ConfigSummary(
            id: "voice", name: name, host: azure.host, voice: azure.voice, isEnabled: isEnabled, tier: .s0,
            requestSize: requestSize, defaultRequestSize: RequestSize.defaultCharacters, requestSizeSource: source,
            firstRequestSize: firstRequestSize, unsupportedReason: nil, hasKey: true, keyID: "3F9A", azure: azure,
            link: nil)
    }

    static func draft(_ saved: ConfigSummary = saved()) throws -> VoiceEditorDraft {
        try #require(VoiceEditorDraft(saved))
    }

    // MARK: hasChanges

    @Test func theSavedVoiceIsNoChange() throws {
        let saved = Self.saved()
        let draft = try Self.draft(saved)
        #expect(!draft.hasChanges(from: saved))
        #expect(draft.changes(from: saved).isEmpty)
        #expect(draft.canSave)
        #expect(draft.options.pitchPercent == 10)
        #expect(draft.options.styleDegree == 1.5)
        #expect(draft.options.laterRequestSize == 600)
        #expect(draft.options.firstRequestSize == 80)
    }

    /// Each field alone is a change, and setting it back is none.
    @Test func everyFieldIsAChangeUntilItIsSetBack() throws {
        let saved = Self.saved()
        let original = try Self.draft(saved)
        let cases: [(String, (inout VoiceEditorDraft) -> Void, AzureVoiceChanges)] = [
            ("name", { $0.name = "Evening" }, AzureVoiceChanges(edits: [.name("Evening")])),
            ("pitch", { $0.options.apply(.pitch(-20)) }, AzureVoiceChanges(edits: [.pitch(percent: -20)])),
            ("style", { $0.options.apply(.style("sad")) }, AzureVoiceChanges(edits: [.style("sad")])),
            ("style strength", { $0.options.apply(.styleDegree(0.8)) }, AzureVoiceChanges(edits: [.styleDegree(0.8)])),
            ("default strength", { $0.options.apply(.styleDegree(1)) }, AzureVoiceChanges(edits: [.styleDegree(nil)])),
            ("role", { $0.options.apply(.role(nil)) }, AzureVoiceChanges(edits: [.role(nil)])),
            ("speaking language", { $0.options.apply(.speakingLanguage("ja-JP")) },
             AzureVoiceChanges(edits: [.speakingLanguage("ja-JP")])),
            ("quality", { $0.options.apply(.outputFormat(AzureVoiceConfig.defaultOutputFormat)) },
             AzureVoiceChanges(edits: [.outputFormat(AzureVoiceConfig.defaultOutputFormat)])),
            ("later requests", { $0.options.apply(.laterRequestSize(1000)) }, AzureVoiceChanges(requestSize: 1000)),
            ("first request", { $0.options.apply(.firstRequestSize(100)) }, AzureVoiceChanges(firstRequestSize: 100)),
            ("tier", { $0.options.apply(.tier(.f0)) }, AzureVoiceChanges(tier: .f0)),
            ("use this voice", { $0.isEnabled = false }, AzureVoiceChanges(isEnabled: false)),
            // requests-6 decision 49: the voice's own speed.
            ("speed", { $0.speed = 1.35 }, AzureVoiceChanges(speed: 1.35)),
            ("voice", { _ = $0.choose(Self.yunxi, savedVoice: Self.xiaoxiao.shortName) },
             AzureVoiceChanges(edits: [
                .voice(Self.yunxi, display: "Yunxi"), .style(nil), .styleDegree(nil), .role(nil), .speakingLanguage(nil),
             ])),
        ]
        for (field, change, expected) in cases {
            var draft = original
            change(&draft)
            #expect(draft.hasChanges(from: saved), "\(field)")
            #expect(draft.changes(from: saved) == expected, "\(field)")
            #expect(draft.canSave, "\(field)")
        }

        // Set back by hand: no change left.
        var draft = original
        draft.options.apply(.pitch(-20))
        draft.isEnabled = false
        draft.speed = 1.5
        #expect(draft.hasChanges(from: saved))
        draft.options.apply(.pitch(10))
        draft.isEnabled = true
        draft.speed = 1
        #expect(!draft.hasChanges(from: saved))
    }

    @Test func theNameIsComparedAsItIsSaved() throws {
        let saved = Self.saved()
        var draft = try Self.draft(saved)
        draft.name = "  Narrator "
        #expect(!draft.hasChanges(from: saved))
        draft.name = "   "
        #expect(draft.hasChanges(from: saved))
        #expect(!draft.canSave, "a voice needs a name")
    }

    /// The saved voice chosen again is no voice change; what the other voice reset stays reset.
    @Test func choosingTheSavedVoiceAgainLeavesNoVoiceChange() throws {
        let saved = Self.saved()
        var draft = try Self.draft(saved)
        let reset = draft.choose(Self.yunxi, savedVoice: Self.xiaoxiao.shortName)
        #expect(reset)
        #expect(draft.voice == Self.yunxi)
        let resetAgain = draft.choose(Self.xiaoxiao, savedVoice: Self.xiaoxiao.shortName)
        #expect(!resetAgain)
        #expect(draft.voice == nil)
        #expect(draft.changes(from: saved).edits.allSatisfy { edit in
            if case .voice = edit { false } else { true }
        })
        #expect(draft.options.style == nil)
    }

    /// Play Sample uses the draft: the chosen voice and the options for it.
    @Test func theSampleUsesTheDraft() throws {
        let saved = Self.saved()
        let azure = try #require(saved.azure)
        var draft = try Self.draft(saved)
        draft.options.apply(.pitch(-20))
        _ = draft.choose(Self.yunxi, savedVoice: azure.voice)
        draft.options.apply(.role("Narrator"))
        let config = draft.config(azure)
        #expect(config.voice == Self.yunxi.shortName)
        #expect(config.voiceChoices.map(\.name) == [Self.yunxi.shortName])
        #expect(config.pitch == "-20%")
        #expect(config.role == "Narrator")
        #expect(config.style == nil)
        #expect(config.region == azure.region)
        #expect(saved.azure == azure, "the saved settings are untouched")
    }

    // MARK: Save and discard

    @Test func saveWritesOnceWithEveryField() async throws {
        let saved = Self.saved()
        let editor = VoiceEditorModel(configID: saved.id, draft: try Self.draft(saved))
        editor.choose(Self.yunxi, saved: try #require(saved.azure))
        editor.draft.name = " Evening "
        editor.draft.options.apply(.pitch(-20))
        editor.draft.options.apply(.role("Narrator"))
        editor.draft.options.apply(.outputFormat(AzureVoiceConfig.defaultOutputFormat))
        editor.draft.options.apply(.laterRequestSize(1000))
        editor.draft.options.apply(.firstRequestSize(100))
        editor.draft.options.apply(.tier(.f0))
        editor.draft.isEnabled = false
        editor.draft.speed = 1.25

        var writes: [AzureVoiceChanges] = []
        let result = await editor.save(from: saved) { changes throws(ConfigSaveFailure) in
            writes.append(changes)
            return AzureVoiceEditResult(affectsAudio: true)
        }
        #expect(result == AzureVoiceEditResult(affectsAudio: true))
        #expect(writes.count == 1)
        #expect(writes.first == AzureVoiceChanges(
            edits: [
                .voice(Self.yunxi, display: "Yunxi"), .name("Evening"), .pitch(percent: -20), .style(nil),
                .styleDegree(nil), .role("Narrator"), .speakingLanguage(nil),
                .outputFormat(AzureVoiceConfig.defaultOutputFormat),
            ],
            requestSize: 1000, firstRequestSize: 100, tier: .f0, isEnabled: false, speed: 1.25))
        #expect(editor.failure == nil)
    }

    @Test func nothingToSaveOrNoNameWritesNothing() async throws {
        let saved = Self.saved()
        let editor = VoiceEditorModel(configID: saved.id, draft: try Self.draft(saved))
        var writes = 0
        var result = await editor.save(from: saved) { _ throws(ConfigSaveFailure) in
            writes += 1
            return AzureVoiceEditResult()
        }
        #expect(result == nil)
        editor.draft.name = " "
        result = await editor.save(from: saved) { _ throws(ConfigSaveFailure) in
            writes += 1
            return AzureVoiceEditResult()
        }
        #expect(result == nil)
        #expect(writes == 0)
    }

    @Test func aFailedSaveKeepsTheDraftAndSaysWhy() async throws {
        let saved = Self.saved()
        let editor = VoiceEditorModel(configID: saved.id, draft: try Self.draft(saved))
        editor.draft.options.apply(.pitch(-20))
        let draft = editor.draft
        let result = await editor.save(from: saved) { _ throws(ConfigSaveFailure) in
            throw .storage(.notFound)
        }
        #expect(result == nil)
        #expect(editor.failure != nil)
        #expect(editor.draft == draft)
        #expect(editor.draft.hasChanges(from: saved))
    }

    @Test func discardLeavesTheSavedVoiceUntouched() async throws {
        let saved = Self.saved()
        let before = saved
        let editor = VoiceEditorModel(configID: saved.id, draft: try Self.draft(saved))
        editor.choose(Self.yunxi, saved: try #require(saved.azure))
        editor.draft.name = "Evening"
        editor.draft.options.apply(.pitch(-20))
        editor.draft.isEnabled = false
        #expect(editor.draft.hasChanges(from: saved))
        #expect(editor.optionsWereReset)

        editor.discard(saved)
        let unchanged = try Self.draft(saved)
        #expect(!editor.draft.hasChanges(from: saved))
        #expect(editor.draft == unchanged)
        #expect(!editor.optionsWereReset)
        #expect(saved == before)
        // A save after Discard Changes has nothing to write.
        var writes = 0
        let result = await editor.save(from: saved) { _ throws(ConfigSaveFailure) in
            writes += 1
            return AzureVoiceEditResult()
        }
        #expect(result == nil)
        #expect(writes == 0)
    }

    /// The draft starts at the saved voice's own speed, and Play Sample asks at the draft's
    /// speed (requests-6 decision 49): another speed is another sample.
    @Test func theSampleUsesTheDraftSpeed() throws {
        var saved = Self.saved()
        saved.speed = 1.35
        var draft = try Self.draft(saved)
        #expect(draft.speed == 1.35)
        #expect(!draft.hasChanges(from: saved))
        let azure = try #require(saved.azure)
        let request = SampleRequest(config: draft.config(azure), text: "你好", key: .config(id: saved.id), speed: draft.speed)
        #expect(request.speed == 1.35)
        draft.speed = 1
        let slower = SampleRequest(config: draft.config(azure), text: "你好", key: .config(id: saved.id), speed: draft.speed)
        #expect(SampleSession.key(request) != SampleSession.key(slower))
    }

    /// The saved speed or Use This Voice changed outside the editor (the player, Siri, the
    /// lock screen): an untouched draft follows it and has no change; a field changed here
    /// stays the user's.
    @Test func untouchedFieldsFollowTheSavedVoice() throws {
        var saved = Self.saved()
        var draft = try Self.draft(saved)
        saved.speed = 1.4
        saved.isEnabled = false
        #expect(draft.hasChanges(from: saved))
        draft.follow(saved)
        #expect(draft.speed == 1.4)
        #expect(!draft.isEnabled)
        #expect(!draft.hasChanges(from: saved))

        draft.speed = 1.2
        saved.speed = 1.6
        saved.isEnabled = true
        draft.follow(saved)
        #expect(draft.speed == 1.2)
        #expect(draft.isEnabled)
        #expect(draft.changes(from: saved) == AzureVoiceChanges(speed: 1.2))
    }

    /// Owner question 24: the usage day on Advanced is a change saved by the checkmark; the
    /// day set from another voice on the key is followed while untouched here.
    @Test func theUsageDayIsAChangeAndFollowsTheKey() throws {
        var saved = Self.saved()
        saved.usageResetDay = 5
        var draft = try Self.draft(saved)
        #expect(draft.usageResetDay == 5)
        draft.usageResetDay = 15
        #expect(draft.changes(from: saved) == AzureVoiceChanges(usageResetDay: 15))
        draft.usageResetDay = 5
        #expect(!draft.hasChanges(from: saved))

        saved.usageResetDay = 9
        draft.follow(saved)
        #expect(draft.usageResetDay == 9)
        draft.usageResetDay = 20
        saved.usageResetDay = 12
        draft.follow(saved)
        #expect(draft.changes(from: saved) == AzureVoiceChanges(usageResetDay: 20))
    }

    /// Calibrate Usage takes the digits typed or pasted ("123,456"), and nothing without any.
    @Test func theCalibrationFigureIsItsDigits() {
        #expect(UsageSettingsSection.figure("123,456") == 123_456)
        #expect(UsageSettingsSection.figure(" 42 ") == 42)
        #expect(UsageSettingsSection.figure("") == nil)
        #expect(UsageSettingsSection.figure("abc") == nil)
        #expect(UsageSettingsSection.figure("1234567890123") == nil)
        #expect(UsageSettingsSection.figure("١٢٣") == nil)
    }
}
