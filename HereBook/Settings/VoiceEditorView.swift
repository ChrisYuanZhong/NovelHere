import AudioStore
import CoreModel
import Listening
import ListeningCoordinator
import Observation
import OSLog
import Storage
import SwiftUI
import TTSConfig
import TTSControl

/// A saved Azure voice (design-2 §8): its name, voice, Play Sample and Advanced, which
/// apply as they change (no Save button, like iOS Settings); the region and the key, which
/// can't change (the key only as "Saved · ID 3F9A", never read for display); whether it is
/// used; and, after a change that makes new audio, the earlier settings' stored audio to
/// keep or delete. A change of the voice or its sound goes to the coordinator first, so the
/// sentence playing finishes and new audio follows (§8.3, the facade's
/// `updateAzureVoice`).
struct VoiceEditorView: View {
    let configID: String
    /// Made when the page appears, not when the list builds its links: a destination view
    /// is made for every row, and the model holds a sample player.
    @State private var editor: VoiceEditorModel?

    var body: some View {
        Group {
            if let editor {
                VoiceEditorForm(configID: configID, editor: editor)
            } else {
                Color.clear
            }
        }
        .onAppear {
            if editor == nil { editor = VoiceEditorModel(configID: configID) }
        }
    }
}

/// The editor's page for a model that exists.
private struct VoiceEditorForm: View {
    let configID: String
    @Bindable var editor: VoiceEditorModel

    @Environment(AppModel.self) private var model
    @State private var pending = PendingChanges()
    @State private var showsPicker = false
    @State private var isFetchingVoices = false
    @State private var isConfirmingDelete = false
    @FocusState private var isEditingName: Bool

    var body: some View {
        if let config = model.configs.first(where: { $0.id == configID }), let azure = config.azure {
            form(config, azure)
                .navigationTitle(config.name)
                .navigationBarTitleDisplayMode(.inline)
                .task { await editor.loadCatalog(host: azure.host, model: model) }
                // A typed name is saved however the field is left: Return, another control,
                // Advanced, Back (review: only Return saved it).
                .onChange(of: isEditingName) { _, editing in
                    if !editing { editor.rename(model) }
                }
                .onDisappear {
                    editor.rename(model)
                    editor.stopSample()
                }
                .saveFailureAlert($editor.failure)
                .saveFailureAlert($pending.failure)
                .cloudConsentSheet(isPresented: $editor.isAskingConsent)
        } else {
            ContentUnavailableView("This Voice Was Removed", systemImage: "cloud")
        }
    }

    private func form(_ config: ConfigSummary, _ azure: AzureVoiceConfig) -> some View {
        let values = editor.shownOptions(AzureOptionValues(azure, summary: config))
        let voiceInfo = editor.voiceInfo(of: azure)
        return Form {
            Section {
                TextField("Name", text: nameBinding(config))
                    .focused($isEditingName)
                    .submitLabel(.done)
                    .onSubmit { editor.rename(model) }
                Button(action: openPicker) {
                    HStack {
                        AzureVoiceRowLabel(name: editor.voiceName(of: azure))
                        if isFetchingVoices { ProgressView() }
                    }
                }
                .tint(.primary)
                .disabled(isFetchingVoices)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if voiceInfo?.isFixedSpeed == true || !azure.supportsProsody {
                        Text("This voice can't change speed or pitch.")
                    }
                    if editor.optionsWereReset {
                        Text("Some options were reset for this voice.")
                    }
                    if let failure = editor.voiceListFailure {
                        FailureLabel(text: failure)
                    }
                    Text("Changing the voice, pitch, style, role, speaking language or quality makes new audio; audio stored before isn't used for it.")
                }
            }

            AzureSampleSection(
                isAvailable: editor.sampleText(azure) != nil, isPlaying: editor.samplePlayer.isPlaying,
                isLoading: editor.isSampleLoading, failure: editor.sampleFailure,
                characters: editor.sampleCharacters(azure, values: values, model: model)
            ) {
                editor.toggleSample(azure, values: values, model: model)
            }

            Section {
                NavigationLink("Advanced") {
                    AzureAdvancedOptionsView(
                        voice: voiceInfo, values: editor.shownOptions(AzureOptionValues(azure, summary: config)),
                        laterSizeNote: laterSizeNote(config)
                    ) { change in
                        editor.apply(change, model: model)
                    }
                }
            }

            if let earlier = editor.earlierAudioSize {
                Section {
                    Text("Audio made with the earlier settings: \(ByteCountText.string(earlier))")
                    Button("Keep") { editor.keepEarlierAudio() }
                    Button("Delete…", role: .destructive) { isConfirmingDelete = true }
                }
                .confirmationDialog(
                    Text("Delete \(ByteCountText.string(earlier)) of audio made with the earlier settings? It can't be used again."),
                    isPresented: $isConfirmingDelete, titleVisibility: .visible
                ) {
                    Button("Delete", role: .destructive) { editor.deleteEarlierAudio(model) }
                }
            }

            Section {
                LabeledContent("Region", value: AzureSetupText.regionNameAndID(id: azure.region))
                if config.hasKey, let keyID = config.keyID {
                    LabeledContent("Key", value: String(localized: "Saved · ID \(keyID)", comment: "Voice editor: the key is saved; the ID is a non-secret mark that tells two keys apart."))
                } else {
                    LabeledContent("Key") {
                        FailureLabel(text: AzureSetupText.noKey)
                    }
                }
            } header: {
                Text("Account")
            } footer: {
                Text("The region and key can't be changed. To use another key, add a new voice.")
            }

            Section {
                Toggle("Use This Voice", isOn: isEnabled)
                if let status = config.statusText(hasCloudConsent: model.cloudConsent != nil) {
                    LabeledContent("Status", value: status)
                }
            }
        }
        .navigationDestination(isPresented: $showsPicker) {
            if let catalog = editor.catalog {
                AzureVoicePicker(catalog: catalog, selected: editor.pendingVoice?.shortName ?? azure.voice) { voice in
                    editor.choose(voice, model: model)
                } refresh: {
                    await editor.refreshVoices(model)
                }
            }
        }
    }

    private func nameBinding(_ config: ConfigSummary) -> Binding<String> {
        Binding(get: { editor.nameDraft ?? config.name }, set: { editor.nameDraft = $0 })
    }

    /// The Voice row: the picker, after fetching the region's list (one request) when it
    /// isn't known yet (a voice saved on an earlier build, or a list never fetched here).
    private func openPicker() {
        if isEditingName { editor.rename(model) }
        if editor.catalog != nil {
            showsPicker = true
            return
        }
        isFetchingVoices = true
        Task {
            if await editor.refreshVoices(model) == nil, editor.catalog != nil { showsPicker = true }
            isFetchingVoices = false
        }
    }

    private func laterSizeNote(_ config: ConfigSummary) -> AzureAdvancedOptionsView.LaterSizeNote? {
        guard config.requestSizeSource == .importedFile else { return nil }
        return AzureAdvancedOptionsView.LaterSizeNote(importedSize: config.requestSize) {
            editor.apply(.laterRequestSize(RequestSize.defaultCharacters), model: model)
        }
    }

    private var isEnabled: Binding<Bool> {
        pending.binding("enabled", stored: { model.configs.first { $0.id == configID }?.isEnabled ?? false }) { isEnabled in
            do throws(StorageError) {
                try await model.services.setConfigEnabled(isEnabled, id: configID)
                return nil
            } catch {
                return error.message
            }
        }
    }
}

/// The editor's state: changes shown until the saved list mirrors them, written one after
/// another (each regenerates the stored config from what is stored, so two must not
/// overlap), the voice list, Play Sample, and the earlier settings' audio.
@Observable
@MainActor
final class VoiceEditorModel {
    let configID: String
    private(set) var catalog: AzureVoiceCatalog?
    /// The name as typed, until it is saved and mirrored.
    var nameDraft: String?
    /// The name being saved now: Return, leaving the field and leaving the page each save
    /// it, once.
    @ObservationIgnored private var savingName: String?
    /// Changes not mirrored yet, by the option they change.
    private var pendingOptions: [String: AzureOptionChange] = [:]
    /// A voice chosen and not mirrored yet.
    private(set) var pendingVoice: AzureVoiceInfo?
    private(set) var optionsWereReset = false
    /// A call needed the consent: the editor presents it (it may be inside the full player).
    var isAskingConsent = false
    private(set) var voiceListFailure: String?
    /// The last change that couldn't be saved, for the alert.
    var failure: String?
    /// Voices whose audio the earlier settings left behind, and its size.
    private var earlierVoices: [VoiceFingerprint] = []
    private(set) var earlierAudioSize: Int64?

    private(set) var sample = AzureSetupModel.SampleState.idle
    let samplePlayer = SamplePlayer()
    @ObservationIgnored private var samples: [String: SampleAudio] = [:]
    @ObservationIgnored private var sampleTask: Task<Void, Never>?
    /// The last write: the next one waits for it.
    @ObservationIgnored private var lastWrite: Task<Void, Never>?

    init(configID: String) {
        self.configID = configID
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

    /// The voice's entry in the region's list (styles, roles, languages), when known.
    func voiceInfo(of config: AzureVoiceConfig) -> AzureVoiceInfo? {
        if let pendingVoice { return pendingVoice }
        return catalog?.voice(named: config.voice)
    }

    func voiceName(of config: AzureVoiceConfig) -> String {
        if let pendingVoice { return AzureSetupText.voiceName(pendingVoice) }
        return AzureSetupText.voiceName(of: config, catalog: catalog)
    }

    // MARK: Changes

    /// The stored options with the changes still being saved laid over them.
    func shownOptions(_ stored: AzureOptionValues) -> AzureOptionValues {
        var values = stored
        for change in pendingOptions.values { values.apply(change) }
        return values
    }

    func rename(_ model: AppModel) {
        guard let draft = nameDraft else { return }
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let stored = model.configs.first(where: { $0.id == configID }), name != stored.name else {
            nameDraft = nil
            return
        }
        guard !name.isEmpty else {
            nameDraft = nil
            return
        }
        guard name != savingName else { return }
        savingName = name
        write(model) { [configID] () async throws(ConfigSaveFailure) -> AzureVoiceEditResult in
            try await model.services.updateAzureVoice(id: configID, .name(name))
        } mirrored: { [configID] in
            model.configs.first { $0.id == configID }?.name == name
        } done: { [weak self] _ in
            if self?.savingName == name { self?.savingName = nil }
            if self?.nameDraft?.trimmingCharacters(in: .whitespacesAndNewlines) == name { self?.nameDraft = nil }
        }
    }

    func choose(_ voice: AzureVoiceInfo, model: AppModel) {
        guard voice.shortName != model.configs.first(where: { $0.id == configID })?.azure?.voice else { return }
        pendingVoice = voice
        let display = AzureSetupText.voiceName(voice)
        write(model) { [configID] () async throws(ConfigSaveFailure) -> AzureVoiceEditResult in
            try await model.services.updateAzureVoice(id: configID, .voice(voice, display: display))
        } mirrored: { [configID] in
            model.configs.first { $0.id == configID }?.azure?.voice == voice.shortName
        } done: { [weak self] result in
            guard let self else { return }
            if pendingVoice == voice { pendingVoice = nil }
            if let result { optionsWereReset = result.optionsReset }
        }
    }

    /// One change on the Advanced page.
    func apply(_ change: AzureOptionChange, model: AppModel) {
        let field = Self.field(of: change)
        pendingOptions[field] = change
        let configID = configID
        let services = model.services
        let isMirrored: () -> Bool = { [configID] in
            guard let config = model.configs.first(where: { $0.id == configID }), let azure = config.azure else { return true }
            var stored = AzureOptionValues(azure, summary: config)
            let before = stored
            stored.apply(change)
            return stored == before
        }
        let finished: (AzureVoiceEditResult?) -> Void = { [weak self] _ in
            guard let self, pendingOptions[field] == change else { return }
            pendingOptions[field] = nil
        }
        let edit: AzureVoiceEdit
        switch change {
        case .pitch(let percent): edit = .pitch(percent: percent)
        case .style(let style): edit = .style(style)
        case .styleDegree(let degree): edit = .styleDegree(abs(degree - 1) < 0.001 ? nil : degree)
        case .role(let role): edit = .role(role)
        case .speakingLanguage(let language): edit = .speakingLanguage(language)
        case .outputFormat(let format): edit = .outputFormat(format)
        case .firstRequestSize(let size):
            storageWrite({ () async throws(StorageError) in try await services.setConfigFirstRequestSize(size, id: configID) },
                         mirrored: isMirrored, done: finished)
            return
        case .laterRequestSize(let size):
            storageWrite({ () async throws(StorageError) in try await services.setConfigRequestSize(size, id: configID) },
                         mirrored: isMirrored, done: finished)
            return
        case .tier(let tier):
            storageWrite({ () async throws(StorageError) in try await services.setConfigTier(tier, id: configID) },
                         mirrored: isMirrored, done: finished)
            return
        }
        write(model, { () async throws(ConfigSaveFailure) -> AzureVoiceEditResult in
            try await services.updateAzureVoice(id: configID, edit)
        }, mirrored: isMirrored, done: finished)
    }

    private static func field(of change: AzureOptionChange) -> String {
        switch change {
        case .pitch: "pitch"
        case .style: "style"
        case .styleDegree: "styleDegree"
        case .role: "role"
        case .speakingLanguage: "speakingLanguage"
        case .outputFormat: "outputFormat"
        case .firstRequestSize: "firstRequestSize"
        case .laterRequestSize: "laterRequestSize"
        case .tier: "tier"
        }
    }

    /// Runs an editor change after the one before it, waits until the saved list shows it,
    /// then notes the earlier settings' audio. A failure is shown and the change dropped.
    private func write(
        _ model: AppModel, _ change: @escaping () async throws(ConfigSaveFailure) -> AzureVoiceEditResult,
        mirrored: @escaping () -> Bool, done: @escaping (AzureVoiceEditResult?) -> Void
    ) {
        let previous = lastWrite
        lastWrite = Task {
            await previous?.value
            #if DEBUG
                let before = model.configs.first(where: { $0.id == self.configID })?.azure?.fingerprint.stableString
            #endif
            do throws(ConfigSaveFailure) {
                let result = try await change()
                #if DEBUG
                    if result.affectsAudio {
                        EditorLog.logger.info("Voice edit saved: from \(before ?? "none", privacy: .public)")
                    }
                #endif
                await PendingChanges.untilMirrored(mirrored)
                #if DEBUG
                    if result.affectsAudio, let azure = model.configs.first(where: { $0.id == self.configID })?.azure {
                        EditorLog.logger.info("Voice edit saved: to \(azure.fingerprint.stableString, privacy: .public)")
                    }
                #endif
                done(result)
                if let earlier = result.earlierVoice { await noteEarlierAudio(earlier, model: model) }
            } catch {
                failure = AzureSetupText.message(error)
                done(nil)
            }
        }
    }

    /// A size, the tier: plain column writes (no new audio).
    private func storageWrite(
        _ change: @escaping () async throws(StorageError) -> Void,
        mirrored: @escaping () -> Bool, done: @escaping (AzureVoiceEditResult?) -> Void
    ) {
        let previous = lastWrite
        lastWrite = Task {
            await previous?.value
            do throws(StorageError) {
                try await change()
                await PendingChanges.untilMirrored(mirrored)
            } catch {
                failure = error.message
            }
            done(nil)
        }
    }

    // MARK: Earlier audio (design-2 §8.4)

    /// After a change that left `voice`'s audio unused by every config: its stored size,
    /// added to the row (shown only when there is some).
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

    var isSampleLoading: Bool { sample == .loading }

    var sampleFailure: String? {
        guard case .failed(let failure) = sample else { return nil }
        return AzureSetupText.message(failure)
    }

    /// The voice to sample: its entry when known, else what its name says (the language
    /// in it, "Multilingual" in it).
    private func sampleVoice(_ config: AzureVoiceConfig) -> AzureVoiceInfo {
        if let info = voiceInfo(of: config) { return info }
        return AzureVoiceInfo(
            shortName: config.voice, locale: AzureVoiceConfig.language(fromVoice: config.voice) ?? config.effectiveLanguage,
            modelSeries: config.voice.localizedCaseInsensitiveContains("Multilingual") ? ["Multilingual"] : [])
    }

    func sampleText(_ config: AzureVoiceConfig) -> String? {
        SampleRequest.text(for: sampleVoice(config))
    }

    /// The settings as they are about to be saved: the voice chosen and the options shown.
    private func draft(_ config: AzureVoiceConfig, values: AzureOptionValues) -> AzureVoiceConfig {
        var draft = values.applied(to: config)
        if let pendingVoice {
            draft.voice = pendingVoice.shortName
            draft.voiceChoices = [AzureVoiceConfig.VoiceChoice(name: pendingVoice.shortName, display: AzureSetupText.voiceName(pendingVoice))]
        }
        return draft
    }

    func sampleCharacters(_ config: AzureVoiceConfig, values: AzureOptionValues, model: AppModel) -> Int? {
        guard let text = sampleText(config) else { return nil }
        return model.services.sampleCountedCharacters(
            SampleRequest(config: draft(config, values: values), text: text, key: .config(id: configID)))
    }

    /// Play Sample with the saved key (read by reference at send time, never here).
    func toggleSample(_ config: AzureVoiceConfig, values: AzureOptionValues, model: AppModel) {
        if samplePlayer.isPlaying || isSampleLoading {
            stopSample()
            return
        }
        guard let text = sampleText(config) else { return }
        let request = SampleRequest(config: draft(config, values: values), text: text, key: .config(id: configID))
        let cacheKey = AzureSetupModel.sampleKey(request, speed: model.settings.playbackRate)
        sample = .loading
        sampleTask?.cancel()
        let kept = samples[cacheKey]
        sampleTask = Task {
            do throws(CloudCallFailure) {
                let audio: SampleAudio
                if let kept {
                    audio = kept
                } else {
                    audio = try await model.services.playSample(request)
                }
                guard !Task.isCancelled else { return }
                samples[cacheKey] = audio
                sample = .idle
                #if DEBUG
                    EditorLog.logger.info("Play Sample: \(audio.countedCharacters, privacy: .public) counted characters, \(kept == nil ? "sent" : "kept", privacy: .public)")
                #endif
                try? await samplePlayer.play(audio) {
                    if AppModel.isAudible(model.nowPlaying.state) { await model.services.coordinator.pause() }
                }
            } catch .needsConsent {
                sample = .idle
                isAskingConsent = true
            } catch .canceled {
                sample = .idle
            } catch {
                sample = Task.isCancelled ? .idle : .failed(error)
            }
        }
    }

    func stopSample() {
        sampleTask?.cancel()
        sampleTask = nil
        samplePlayer.stop()
        if sample == .loading { sample = .idle }
    }
}

#if DEBUG
    enum EditorLog {
        nonisolated static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "VoiceEditor")
    }
#endif
