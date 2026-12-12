import AudioStore
import CoreModel
import Foundation
import Listening
import ListeningContracts
import Observation
import SwiftUI
import TTSConfig

/// The OpenAI-compatible voice editor's draft (decision 46's way, decision 96): what the
/// page shows, made from the saved voice when the page opens, saved all at once by the
/// checkmark. The server and whether it takes a key can't change.
struct OpenAICompatibleEditorDraft: Equatable {
    var name: String
    var modelName: String
    var voice: String
    var voiceChoices: [OpenAICompatibleVoiceConfig.VoiceChoice]
    var options: OpenAICompatibleOptionValues
    var isEnabled: Bool
    var speed: Double
    /// The day the key's usage month starts (1...28, UTC; owner question 24), on Advanced.
    var usageResetDay: Int
    /// The saved Use This Voice, speed and usage day the draft started from or last
    /// followed (`follow`).
    private var savedIsEnabled: Bool
    private var savedSpeed: Double
    private var savedUsageResetDay: Int

    init?(_ saved: ConfigSummary) {
        guard let config = saved.openAICompatible else { return nil }
        name = saved.name
        modelName = config.model
        voice = config.voice
        voiceChoices = config.voiceChoices.isEmpty ? [.init(name: config.voice)] : config.voiceChoices
        options = OpenAICompatibleOptionValues(config, summary: saved)
        isEnabled = saved.isEnabled
        speed = saved.speed
        usageResetDay = saved.usageResetDay
        savedIsEnabled = saved.isEnabled
        savedSpeed = saved.speed
        savedUsageResetDay = saved.usageResetDay
    }

    /// The saved speed or Use This Voice changed outside the editor: a field not changed
    /// here follows it (as `VoiceEditorDraft.follow`).
    mutating func follow(_ saved: ConfigSummary) {
        if isEnabled == savedIsEnabled { isEnabled = saved.isEnabled }
        if abs(speed - savedSpeed) <= 0.001 { speed = saved.speed }
        if usageResetDay == savedUsageResetDay { usageResetDay = saved.usageResetDay }
        savedIsEnabled = saved.isEnabled
        savedSpeed = saved.speed
        savedUsageResetDay = saved.usageResetDay
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var canSave: Bool {
        !trimmedName.isEmpty && !modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !voice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The settings as they would be saved (at 1×; the speed is the row's).
    func config(_ saved: OpenAICompatibleVoiceConfig) -> OpenAICompatibleVoiceConfig {
        var config = saved
        config.model = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        config.voice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        config.voiceChoices = voiceChoices
        config.serverRate = nil
        return options.applied(to: config)
    }

    func changes(from saved: ConfigSummary) -> OpenAICompatibleVoiceChanges {
        guard let stored = saved.openAICompatible else { return OpenAICompatibleVoiceChanges() }
        var unchanged = stored
        unchanged.serverRate = nil
        var changes = OpenAICompatibleVoiceChanges()
        if trimmedName != saved.name { changes.name = trimmedName }
        let edited = config(stored)
        if edited != unchanged { changes.config = edited }
        let before = OpenAICompatibleOptionValues(stored, summary: saved)
        if options.laterRequestSize != before.laterRequestSize { changes.requestSize = options.laterRequestSize }
        if options.effectiveFirstRequestSize != before.firstRequestSize {
            changes.firstRequestSize = options.effectiveFirstRequestSize
        }
        if options.requestsPerMinute != before.requestsPerMinute { changes.requestsPerMinute = options.requestsPerMinute }
        if options.monthlyAllowance != before.monthlyAllowance { changes.monthlyAllowance = options.monthlyAllowance }
        if isEnabled != saved.isEnabled { changes.isEnabled = isEnabled }
        if abs(speed - saved.speed) > 0.001 { changes.speed = speed }
        if usageResetDay != saved.usageResetDay { changes.usageResetDay = usageResetDay }
        return changes
    }

    func hasChanges(from saved: ConfigSummary) -> Bool {
        !changes(from: saved).isEmpty
    }
}

/// The editor's state: the draft and its save, the server's lists, Play Sample, and the
/// earlier settings' audio (as the Azure editor has them).
@Observable
@MainActor
final class OpenAICompatibleEditorModel {
    let configID: String
    var draft: OpenAICompatibleEditorDraft
    private(set) var isSaving = false
    var isAskingConsent = false
    var failure: String?
    /// The server's models and voices, once fetched here (Refresh).
    private(set) var info: OpenAICompatibleServerInfo?
    private(set) var isRefreshing = false
    private(set) var refreshFailure: String?
    private var earlierVoices: [VoiceFingerprint] = []
    private(set) var earlierAudioSize: Int64?
    let sample = SampleSession(wording: OpenAICompatibleText.message)

    init(configID: String, draft: OpenAICompatibleEditorDraft) {
        self.configID = configID
        self.draft = draft
    }

    /// The server's models once fetched here (empty: it doesn't list them); nil before.
    var models: [String]? { info.map { OpenAICompatibleText.sortedModels($0.models ?? []) } }

    var voiceDisplayName: String {
        draft.voiceChoices.first { $0.name == draft.voice }?.display ?? draft.voice
    }

    /// Refresh: the server's lists with the saved key (no audio, nothing counted).
    func refresh(_ model: AppModel) async {
        isRefreshing = true
        refreshFailure = nil
        defer { isRefreshing = false }
        do throws(CloudCallFailure) {
            info = try await model.services.refreshOpenAICompatibleLists(configID: configID)
        } catch .needsConsent {
            isAskingConsent = true
        } catch {
            let message = OpenAICompatibleText.message(error)
            refreshFailure = message
            // Said, not only shown in the footer, as the setups' failures are.
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
    }

    func discard(_ saved: ConfigSummary) {
        sample.stop()
        if let unchanged = OpenAICompatibleEditorDraft(saved) { draft = unchanged }
    }

    /// The checkmark: every change in one write, then until the list shows it, then the
    /// earlier settings' audio. False when nothing was saved.
    func save(_ model: AppModel) async -> Bool {
        guard !isSaving, let saved = model.configs.first(where: { $0.id == configID }) else { return false }
        let changes = draft.changes(from: saved)
        guard !changes.isEmpty, draft.canSave else { return false }
        isSaving = true
        defer { isSaving = false }
        sample.stop()
        let saving = draft
        let result: AzureVoiceEditResult
        do throws(ConfigSaveFailure) {
            result = try await model.services.saveOpenAICompatibleVoice(id: configID, changes)
        } catch {
            failure = AzureSetupText.message(error)
            return false
        }
        let configID = configID
        await PendingChanges.untilMirrored {
            model.configs.first { $0.id == configID }.map { !saving.hasChanges(from: $0) } ?? true
        }
        if let earlier = result.earlierVoice { await noteEarlierAudio(earlier, model: model) }
        return true
    }

    private func noteEarlierAudio(_ voice: VoiceFingerprint, model: AppModel) async {
        if !earlierVoices.contains(where: { $0.isSameVoice(as: voice) }) { earlierVoices.append(voice) }
        let current = model.configs.compactMap { $0.azure?.fingerprint ?? $0.openAICompatible?.fingerprint }
        earlierVoices.removeAll { earlier in current.contains { $0.isSameVoice(as: earlier) } }
        guard !earlierVoices.isEmpty, let amount = try? await model.services.audioSize(ofVoices: earlierVoices) else {
            earlierAudioSize = nil
            return
        }
        earlierAudioSize = amount.byteCount > 0 ? amount.byteCount : nil
    }

    func keepEarlierAudio() {
        earlierVoices = []
        earlierAudioSize = nil
    }

    func deleteEarlierAudio(_ model: AppModel) {
        let voices = earlierVoices
        keepEarlierAudio()
        Task { await model.services.discardAudio(ofVoices: voices) }
    }

    // MARK: Play Sample

    var sampleText: String { SampleRequest.text(forLanguage: AzureSetupText.appLanguage) }

    private func sampleRequest(_ saved: OpenAICompatibleVoiceConfig) -> SampleRequest {
        SampleRequest(config: draft.config(saved), text: sampleText, key: .config(id: configID), speed: draft.speed)
    }

    func sampleCharacters(_ saved: OpenAICompatibleVoiceConfig, model: AppModel) -> Int? {
        draft.options.monthlyAllowance == .none ? nil : model.services.sampleCountedCharacters(sampleRequest(saved))
    }

    /// Play Sample with the draft's settings and the saved key (read at send time), at the
    /// draft's speed.
    func toggleSample(_ saved: OpenAICompatibleVoiceConfig, model: AppModel) {
        if sample.isActive {
            sample.stop()
            return
        }
        sample.play(sampleRequest(saved), model: model) { [weak self] in self?.isAskingConsent = true }
    }
}
