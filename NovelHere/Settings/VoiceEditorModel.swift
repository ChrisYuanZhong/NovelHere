import AudioStore
import CoreModel
import Listening
import ListeningContracts
import ListeningCoordinator
import Observation
import OSLog
import Storage
import SwiftUI
import TTSConfig
import TTSControl

/// The editor's state: the draft and its save, the voice list, Play Sample, and the earlier
/// settings' audio.
@Observable
@MainActor
final class VoiceEditorModel {
    let configID: String
    private(set) var catalog: AzureVoiceCatalog?
    /// What the page shows (decision 46): saved only by the checkmark.
    var draft: VoiceEditorDraft
    /// The voice chosen last reset options it lacks.
    private(set) var optionsWereReset = false
    /// The checkmark's save is under way.
    private(set) var isSaving = false
    /// A call needed the consent: the editor presents it (it may be inside the full player).
    var isAskingConsent = false
    private(set) var voiceListFailure: String?
    /// The save that failed, for the alert.
    var failure: String?
    /// Voices whose audio the earlier settings left behind, and its size.
    private var earlierVoices: [VoiceFingerprint] = []
    private(set) var earlierAudioSize: Int64?

    #if DEBUG
        let sample = SampleSession(logger: EditorLog.logger)
    #else
        let sample = SampleSession()
    #endif

    init(configID: String, draft: VoiceEditorDraft) {
        self.configID = configID
        self.draft = draft
    }

    // MARK: Voice list

    func loadCatalog(host: String, model: AppModel) async {
        if catalog == nil { catalog = await model.voiceCatalog(host: host) }
    }

    /// The Voice row's fetch and the picker's Refresh: one request with the saved key.
    /// Returns the failure's wording, nil when the list came.
    @discardableResult
    func refreshVoices(_ model: AppModel) async -> String? {
        voiceListFailure = nil
        do throws(CloudCallFailure) {
            let fetched = try await model.services.refreshAzureVoices(configID: configID)
            model.keep(fetched)
            catalog = fetched
            return nil
        } catch .needsConsent {
            isAskingConsent = true
            return nil
        } catch {
            let message = AzureSetupText.message(error)
            voiceListFailure = message
            return message
        }
    }

    /// The draft voice's entry in the region's list (styles, roles, languages), when known.
    func voiceInfo(of config: AzureVoiceConfig) -> AzureVoiceInfo? {
        if let voice = draft.voice { return voice }
        return catalog?.voice(named: config.voice)
    }

    func voiceName(of config: AzureVoiceConfig) -> String {
        if let voice = draft.voice { return AzureSetupText.voiceName(voice) }
        return AzureSetupText.voiceName(of: config, catalog: catalog)
    }

    // MARK: The draft (decision 46)

    func choose(_ voice: AzureVoiceInfo, saved: AzureVoiceConfig) {
        optionsWereReset = draft.choose(voice, savedVoice: saved.voice)
    }

    /// Discard Changes: the draft goes back to the saved voice; nothing is written.
    func discard(_ saved: ConfigSummary) {
        sample.stop()
        if let unchanged = VoiceEditorDraft(saved) { draft = unchanged }
        optionsWereReset = false
    }

    /// The checkmark: every change of the draft in one write, then until the saved list
    /// shows it, then the earlier settings' audio. False when nothing was saved (the
    /// failure is in `failure`, the draft kept).
    func save(_ model: AppModel) async -> Bool {
        guard !isSaving, let saved = model.configs.first(where: { $0.id == configID }) else { return false }
        isSaving = true
        defer { isSaving = false }
        sample.stop()
        let services = model.services
        let configID = configID
        #if DEBUG
            let before = saved.azure?.fingerprint.stableString
        #endif
        let saving = draft
        guard let result = await save(from: saved, write: { changes throws(ConfigSaveFailure) in
            try await services.saveAzureVoice(id: configID, changes)
        }) else { return false }
        await PendingChanges.untilMirrored {
            model.configs.first { $0.id == configID }.map { !saving.hasChanges(from: $0) } ?? true
        }
        #if DEBUG
            if result.affectsAudio {
                EditorLog.logger.info("Voice edit saved: from \(before ?? "none", privacy: .public)")
                if let azure = model.configs.first(where: { $0.id == configID })?.azure {
                    EditorLog.logger.info("Voice edit saved: to \(azure.fingerprint.stableString, privacy: .public)")
                }
            }
        #endif
        if let earlier = result.earlierVoice { await noteEarlierAudio(earlier, model: model) }
        return true
    }

    /// The draft's changes from `saved`, written with one call of `write`. Nil when there
    /// was nothing to save, no name, or the write failed (its wording in `failure`).
    func save(
        from saved: ConfigSummary, write: (AzureVoiceChanges) async throws(ConfigSaveFailure) -> AzureVoiceEditResult
    ) async -> AzureVoiceEditResult? {
        let changes = draft.changes(from: saved)
        guard !changes.isEmpty, draft.canSave else { return nil }
        #if DEBUG
            EditorLog.logger.info(
                "Voice draft saved at once: \(changes.edits.count, privacy: .public) edits, columns \(changes.requestSize != nil || changes.firstRequestSize != nil || changes.tier != nil || changes.isEnabled != nil, privacy: .public)")
        #endif
        do throws(ConfigSaveFailure) {
            return try await write(changes)
        } catch {
            failure = AzureSetupText.message(error)
            return nil
        }
    }

    // MARK: Earlier audio (design-2 §8.4)

    /// After a save that left `voice`'s audio unused by every config: its stored size, for
    /// the question (asked only when there is some).
    private func noteEarlierAudio(_ voice: VoiceFingerprint, model: AppModel) async {
        if !earlierVoices.contains(where: { $0.isSameVoice(as: voice) }) { earlierVoices.append(voice) }
        let current = model.configs.compactMap { $0.azure?.fingerprint }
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

    /// The voice to sample: its entry when known, else what its name says (the language
    /// in it, "Multilingual" in it).
    private func sampleVoice(_ config: AzureVoiceConfig) -> AzureVoiceInfo {
        if let info = voiceInfo(of: config) { return info }
        return AzureVoiceInfo(
            shortName: config.voice, locale: AzureVoiceConfig.language(fromVoice: config.voice) ?? config.effectiveLanguage,
            modelSeries: config.voice.localizedCaseInsensitiveContains("Multilingual") ? ["Multilingual"] : [])
    }

    func sampleText(_ config: AzureVoiceConfig) -> String? {
        SampleRequest.text(for: sampleVoice(config), speakingLanguage: draft.options.speakingLanguage)
    }

    func sampleCharacters(_ config: AzureVoiceConfig, model: AppModel) -> Int? {
        guard let text = sampleText(config) else { return nil }
        return model.services.sampleCountedCharacters(
            SampleRequest(config: draft.config(config), text: text, key: .config(id: configID), speed: draft.speed))
    }

    /// Play Sample with the draft's settings and the saved key (read by reference at send
    /// time, never here), at the draft's speed (requests-6 decision 49).
    func toggleSample(_ config: AzureVoiceConfig, model: AppModel) {
        if sample.isActive {
            sample.stop()
            return
        }
        guard let text = sampleText(config) else { return }
        let request = SampleRequest(config: draft.config(config), text: text, key: .config(id: configID), speed: draft.speed)
        sample.play(request, model: model) { [weak self] in self?.isAskingConsent = true }
    }
}

#if DEBUG
    enum EditorLog {
        nonisolated static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "VoiceEditor")
    }
#endif
