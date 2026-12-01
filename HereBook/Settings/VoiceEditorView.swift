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

/// A saved Azure voice (design-2 §8, decision 46): its name, voice, speed (requests-6
/// decision 49), Play Sample, Advanced and Use This Voice, edited as a draft the way an iOS
/// Contacts card is. While the draft
/// differs from the saved voice a checkmark saves all of it at once (one write, one change
/// for playback: the sentence playing finishes and new audio follows, design-2 §8.3) and
/// goes back to the list; Back then asks before it drops the changes, and the swipe back is
/// off. The region and the key can't change (the key only as "Saved · ID 3F9A", never read
/// for display). After a save that leaves the earlier settings' audio unused, it asks
/// whether to keep or delete that audio.
struct VoiceEditorView: View {
    let configID: String
    @Environment(AppModel.self) private var model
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
            guard editor == nil, let saved = model.configs.first(where: { $0.id == configID }),
                  let draft = VoiceEditorDraft(saved) else { return }
            editor = VoiceEditorModel(configID: configID, draft: draft)
        }
    }
}

/// The editor's page for a model that exists.
private struct VoiceEditorForm: View {
    let configID: String
    @Bindable var editor: VoiceEditorModel

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var showsPicker = false
    @State private var isFetchingVoices = false
    @State private var isConfirmingDiscard = false
    @State private var isOfferingEarlierAudio = false
    @FocusState private var isEditingName: Bool

    var body: some View {
        if let config = model.configs.first(where: { $0.id == configID }), let azure = config.azure {
            let hasChanges = editor.draft.hasChanges(from: config)
            form(config, azure)
                .navigationTitle(config.name)
                .navigationBarTitleDisplayMode(.inline)
                // With changes the back button is the editor's own, which asks first; hiding
                // the system one also turns off the swipe back, so nothing is dropped silently.
                .navigationBarBackButtonHidden(hasChanges)
                .interactiveDismissDisabled(hasChanges)
                .toolbar {
                    if hasChanges { toolbar(config) }
                }
                .task { await editor.loadCatalog(host: azure.host, model: model) }
                .onDisappear { editor.stopSample() }
                .saveFailureAlert($editor.failure)
                .cloudConsentSheet(isPresented: $editor.isAskingConsent)
                .confirmationDialog(
                    Text("Delete \(ByteCountText.string(editor.earlierAudioSize ?? 0)) of audio made with the earlier settings? It can't be used again."),
                    isPresented: $isOfferingEarlierAudio, titleVisibility: .visible
                ) {
                    Button("Delete", role: .destructive) { editor.deleteEarlierAudio(model) }
                    Button("Keep", role: .cancel) { editor.keepEarlierAudio() }
                }
                // The voice is saved: the question answered (or dismissed), back to the list.
                .onChange(of: isOfferingEarlierAudio) { _, isOffering in
                    if !isOffering { dismiss() }
                }
        } else {
            ContentUnavailableView("This Voice Was Removed", systemImage: "cloud")
        }
    }

    /// Back that asks, anchored to the button (a small popover, as in Contacts), and the
    /// checkmark (the system's Done).
    @ToolbarContentBuilder
    private func toolbar(_ config: ConfigSummary) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                isConfirmingDiscard = true
            } label: {
                Label {
                    Text("Back")
                } icon: {
                    // The system back chevron: the bar draws a symbol at its own weight, so
                    // the weight comes with the image.
                    Image(uiImage: Self.backChevron)
                }
            }
            .disabled(editor.isSaving)
            .confirmationDialog(
                "Are you sure you want to discard your changes?", isPresented: $isConfirmingDiscard,
                titleVisibility: .visible
            ) {
                Button("Discard Changes", role: .destructive) {
                    editor.discard(config)
                    dismiss()
                }
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Done", systemImage: "checkmark", role: .confirm, action: save)
                .disabled(!editor.draft.canSave || editor.isSaving)
        }
    }

    private static let backChevron = UIImage(
        systemName: "chevron.backward", withConfiguration: UIImage.SymbolConfiguration(weight: .semibold)
    )?.withRenderingMode(.alwaysTemplate) ?? UIImage()

    private func form(_ config: ConfigSummary, _ azure: AzureVoiceConfig) -> some View {
        let voiceInfo = editor.voiceInfo(of: azure)
        return Form {
            Section {
                TextField("Name", text: $editor.draft.name)
                    .focused($isEditingName)
                    .submitLabel(.done)
                Button(action: openPicker) {
                    HStack {
                        AzureVoiceRowLabel(name: editor.voiceName(of: azure))
                        if isFetchingVoices { ProgressView() }
                    }
                }
                .tint(.primary)
                .disabled(isFetchingVoices)
                let isFixedSpeed = voiceInfo?.isFixedSpeed == true || !editor.draft.config(azure).supportsProsody
                VoiceSpeedRow(
                    shown: editor.draft.speed, isFixedSpeed: isFixedSpeed,
                    drag: { raw in
                        editor.draft.speed = PlayerSpeedStep.dragged(raw, from: editor.draft.speed, in: PlaybackRate.range)
                    },
                    step: { up in
                        editor.draft.speed = PlayerSpeedStep.stepped(editor.draft.speed, up: up, in: PlaybackRate.range)
                    })
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if voiceInfo?.isFixedSpeed == true || !editor.draft.config(azure).supportsProsody {
                        Text("This voice can't change speed or pitch.")
                    }
                    if editor.optionsWereReset {
                        Text("Some options were reset for this voice.")
                    }
                    if let failure = editor.voiceListFailure {
                        FailureLabel(text: failure)
                    }
                    Text("Changing the voice, speed, pitch, style, role, speaking language or quality makes new audio. Audio made before is kept as the short-term buffer.")
                }
            }

            AzureSampleSection(
                isAvailable: editor.sampleText(azure) != nil, isPlaying: editor.samplePlayer.isPlaying,
                isLoading: editor.isSampleLoading, failure: editor.sampleFailure,
                characters: editor.sampleCharacters(azure, model: model)
            ) {
                editor.toggleSample(azure, model: model)
            }

            Section {
                NavigationLink("Advanced") {
                    AzureAdvancedOptionsView(
                        voice: voiceInfo, values: editor.draft.options, laterSizeNote: laterSizeNote(config)
                    ) { change in
                        editor.draft.options.apply(change)
                    }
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
                Toggle("Use This Voice", isOn: $editor.draft.isEnabled)
                if let status = config.statusText(hasCloudConsent: model.cloudConsent != nil) {
                    LabeledContent("Status", value: status)
                }
            }
        }
        .disabled(editor.isSaving)
        .navigationDestination(isPresented: $showsPicker) {
            if let catalog = editor.catalog {
                AzureVoicePicker(catalog: catalog, selected: editor.draft.voice?.shortName ?? azure.voice) { voice in
                    editor.choose(voice, saved: azure)
                } refresh: {
                    await editor.refreshVoices(model)
                }
            }
        }
    }

    /// The checkmark: the draft saved in one write, then back to the list, after the
    /// earlier settings' audio question when the save left some.
    private func save() {
        isEditingName = false
        Task {
            guard await editor.save(model) else { return }
            if editor.earlierAudioSize != nil {
                isOfferingEarlierAudio = true
            } else {
                dismiss()
            }
        }
    }

    /// The Voice row: the picker, after fetching the region's list (one request) when it
    /// isn't known yet (a voice saved on an earlier build, or a list never fetched here).
    private func openPicker() {
        isEditingName = false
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

    /// "700, from the imported file." with "Use 1,000", while the draft keeps that size.
    private func laterSizeNote(_ config: ConfigSummary) -> AzureAdvancedOptionsView.LaterSizeNote? {
        guard config.requestSizeSource == .importedFile, editor.draft.options.laterRequestSize == config.requestSize
        else { return nil }
        return AzureAdvancedOptionsView.LaterSizeNote(importedSize: config.requestSize) {
            editor.draft.options.apply(.laterRequestSize(RequestSize.defaultCharacters))
        }
    }
}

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

    private(set) var sample = AzureSetupModel.SampleState.idle
    let samplePlayer = SamplePlayer()
    @ObservationIgnored private var samples: [String: SampleAudio] = [:]
    @ObservationIgnored private var sampleTask: Task<Void, Never>?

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
        stopSample()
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
        stopSample()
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

    func sampleCharacters(_ config: AzureVoiceConfig, model: AppModel) -> Int? {
        guard let text = sampleText(config) else { return nil }
        return model.services.sampleCountedCharacters(
            SampleRequest(config: draft.config(config), text: text, key: .config(id: configID), speed: draft.speed))
    }

    /// Play Sample with the draft's settings and the saved key (read by reference at send
    /// time, never here).
    func toggleSample(_ config: AzureVoiceConfig, model: AppModel) {
        if samplePlayer.isPlaying || isSampleLoading {
            stopSample()
            return
        }
        guard let text = sampleText(config) else { return }
        // At the draft's speed (requests-6 decision 49).
        let request = SampleRequest(config: draft.config(config), text: text, key: .config(id: configID), speed: draft.speed)
        let cacheKey = AzureSetupModel.sampleKey(request, speed: request.speed)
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
                    EditorLog.logger.info("Play Sample: \(audio.countedCharacters, privacy: .public) counted characters, \(kept == nil ? "sent" : "kept", privacy: .public), voice \(request.config.voice, privacy: .public), pitch \(request.config.pitch ?? "none", privacy: .public)")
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

/// A voice's own speed (requests-6 decision 49), as the voice editor and On-Device Voices
/// show it: "Speed" with the value ("1.35×") over a slider from the tortoise to the hare,
/// on the player's grid with its sticky 1× (`PlayerSpeedStep`); VoiceOver steps the grid.
/// A Fixed Speed voice reads "1× (this voice has a fixed speed)" and can't be moved.
struct VoiceSpeedRow: View {
    let shown: Double
    var isFixedSpeed = false
    /// The slider's raw value, while dragged.
    let drag: @MainActor (Double) -> Void
    /// VoiceOver's adjustable action: one grid step up (true) or down.
    let step: @MainActor (Bool) -> Void
    /// A drag began (true) or ended.
    var editing: @MainActor (Bool) -> Void = { _ in }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let range = PlaybackRate.range
        let value = isFixedSpeed ? PlaybackRate.normal : shown
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent {
                if isFixedSpeed {
                    Text("1× (this voice has a fixed speed)")
                } else {
                    Text(verbatim: PlayerFormat.rate(value)).monospacedDigit()
                }
            } label: {
                Text("Speed")
            }
            .accessibilityHidden(true)
            Slider(
                value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: drag),
                in: range,
                neutralValue: 1,
                label: { Text("Speed") },
                minimumValueLabel: {
                    if !dynamicTypeSize.isAccessibilitySize { Image(systemName: "tortoise.fill").accessibilityHidden(true) }
                },
                maximumValueLabel: {
                    if !dynamicTypeSize.isAccessibilitySize { Image(systemName: "hare.fill").accessibilityHidden(true) }
                },
                onEditingChanged: editing
            )
            .disabled(isFixedSpeed)
            .accessibilityValue(isFixedSpeed
                ? Text("1× (this voice has a fixed speed)") : Text(verbatim: PlayerFormat.spokenRate(value)))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(true)
                case .decrement: step(false)
                @unknown default: break
                }
            }
        }
    }
}
