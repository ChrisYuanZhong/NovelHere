import AudioStore
import CoreModel
import Listening
import ListeningContracts
import ListeningCoordinator
import Storage
import SwiftUI
import TTSConfig
import TTSControl

/// A saved Azure voice (design-2 §8, decision 46): its name, voice, speed (requests-6
/// decision 49), Play Sample, Advanced and Use This Voice, edited as a draft the way an iOS
/// Contacts card is. While the draft differs from the saved voice a checkmark saves all of it
/// at once (one write, one change for playback: an audio-affecting save restarts the current
/// sentence with the new settings, like a speed change, PLAN 5.6) and goes back to the list; Back then asks before it drops the changes, and the swipe back is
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
            // The bar stays through the save and while the earlier audio question is up: it
            // rises from the checkmark, and the save has made the draft the saved voice
            // already (the save ends, and the question comes, in one step).
            let showsEditBar = hasChanges || editor.isSaving || isOfferingEarlierAudio
            form(config, azure)
                .navigationTitle(config.name)
                .navigationBarTitleDisplayMode(.inline)
                // With changes the back button is the editor's own, which asks first; hiding
                // the system one also turns off the swipe back, so nothing is dropped silently.
                .navigationBarBackButtonHidden(showsEditBar)
                .interactiveDismissDisabled(showsEditBar)
                .toolbar {
                    if showsEditBar { toolbar(config) }
                }
                .task { await editor.loadCatalog(host: azure.host, model: model) }
                .onDisappear { editor.sample.stop() }
                .stopsSampleWhenBookPlays { editor.sample.stop() }
                // The player, Siri or the lock screen changed the saved speed, the player's
                // voice list the switch, or another voice on the key the usage day: the
                // fields not changed here follow.
                .onChange(of: config.speed, followSaved)
                .onChange(of: config.isEnabled, followSaved)
                .onChange(of: config.usageResetDay, followSaved)
                .saveFailureAlert($editor.failure)
                .cloudConsentSheet(isPresented: $editor.isAskingConsent)
                // The voice is saved: the question answered (or dismissed), back to the list.
                .onChange(of: isOfferingEarlierAudio) { _, isOffering in
                    if !isOffering { dismiss() }
                }
        } else {
            ContentUnavailableView("This Voice Was Removed", systemImage: "server.rack")
        }
    }

    /// Back that asks, anchored to the button (a small popover, as in Contacts), and the
    /// checkmark (the system's Done), with the question after a save anchored to it too.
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
            .disabled(editor.isSaving || isOfferingEarlierAudio)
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
            ConfirmButton("Done", systemImage: "checkmark", action: save)
                .disabled(!editor.draft.canSave || editor.isSaving || isOfferingEarlierAudio)
                .confirmationDialog(
                    Text("Delete \(ByteCountText.string(editor.earlierAudioSize ?? 0)) of audio made with the earlier settings? It can't be used again."),
                    isPresented: $isOfferingEarlierAudio, titleVisibility: .visible
                ) {
                    Button("Delete", role: .destructive) { editor.deleteEarlierAudio(model) }
                    Button("Keep", role: .cancel) { editor.keepEarlierAudio() }
                }
        }
    }

    private static let backChevron = UIImage(
        systemName: "chevron.backward", withConfiguration: UIImage.SymbolConfiguration(weight: .semibold)
    )?.withRenderingMode(.alwaysTemplate) ?? UIImage()

    private func form(_ config: ConfigSummary, _ azure: AzureVoiceConfig) -> some View {
        let voiceInfo = editor.voiceInfo(of: azure)
        let isFixedSpeed = voiceInfo?.isFixedSpeed == true || !editor.draft.config(azure).supportsProsody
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
                    if isFixedSpeed {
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
                isAvailable: editor.sampleText(azure) != nil, isPlaying: editor.sample.player.isPlaying,
                isLoading: editor.sample.isLoading, failure: editor.sample.failure,
                characters: editor.sampleCharacters(azure, model: model),
                hasMonthlyAllowance: editor.draft.options.tier.mayHaveMonthlyQuota
            ) {
                editor.toggleSample(azure, model: model)
            }

            Section {
                NavigationLink("Advanced") {
                    AzureAdvancedOptionsView(
                        voice: voiceInfo, isFixedSpeed: isFixedSpeed, values: editor.draft.options,
                        laterSizeNote: laterSizeNote(config), usage: (configID, $editor.draft.usageResetDay)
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
                        FailureValue(text: AzureSetupText.noKey)
                    }
                }
            } header: {
                Text("Account")
            } footer: {
                Text("The region and key can't be changed. To use another key, add a new voice.")
            }

            if let meter = model.usage.first(where: { $0.configIDs.contains(configID) }) {
                PlayerUsageSection(meter: meter, configID: configID)
            }

            Section {
                Toggle("Use This Voice", isOn: $editor.draft.isEnabled)
                if let status = config.statusText(hasCloudConsent: model.cloudConsent != nil) {
                    LabeledContent("Status", value: status)
                }
            }

            RemoveVoiceSection(config: config) { dismiss() }
        }
        .readableWidth()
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

    private func followSaved() {
        if let saved = model.configs.first(where: { $0.id == configID }) { editor.draft.follow(saved) }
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
            if let failure = await editor.refreshVoices(model) {
                // Said, not only shown in the footer: the picker doesn't open. (The picker's
                // own Refresh shows its failure in an alert instead.)
                AccessibilityNotification.Announcement(failure).post()
            } else if editor.catalog != nil {
                showsPicker = true
            }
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
