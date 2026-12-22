import CoreModel
import Listening
import ListeningContracts
import SwiftUI
import TTSConfig

/// A saved OpenAI-compatible voice (decision 96), edited as a draft like the Azure editor
/// (decision 46): name, model, voice and its list, speed, Play Sample, Advanced, Use This
/// Voice. A checkmark saves all of it at once; Back with changes asks first. The server and
/// the key can't change.
struct OpenAICompatibleEditorView: View {
    let configID: String
    @Environment(AppModel.self) private var model
    @State private var editor: OpenAICompatibleEditorModel?

    var body: some View {
        Group {
            if let editor {
                OpenAICompatibleEditorForm(configID: configID, editor: editor)
            } else {
                Color.clear
            }
        }
        .onAppear {
            guard editor == nil, let saved = model.configs.first(where: { $0.id == configID }),
                  let draft = OpenAICompatibleEditorDraft(saved) else { return }
            editor = OpenAICompatibleEditorModel(configID: configID, draft: draft)
        }
    }
}

private struct OpenAICompatibleEditorForm: View {
    let configID: String
    @Bindable var editor: OpenAICompatibleEditorModel

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var isConfirmingDiscard = false
    @State private var isOfferingEarlierAudio = false
    @FocusState private var isEditingName: Bool

    var body: some View {
        if let config = model.configs.first(where: { $0.id == configID }), let saved = config.openAICompatible {
            let hasChanges = editor.draft.hasChanges(from: config)
            // The bar stays through the save and while the earlier audio question is up: it
            // rises from the checkmark, and the save has made the draft the saved voice
            // already (the save ends, and the question comes, in one step).
            let showsEditBar = hasChanges || editor.isSaving || isOfferingEarlierAudio
            form(config, saved)
                .navigationTitle(config.name)
                .navigationBarTitleDisplayMode(.inline)
                .navigationBarBackButtonHidden(showsEditBar)
                .interactiveDismissDisabled(showsEditBar)
                .toolbar {
                    if showsEditBar { toolbar(config) }
                }
                .onDisappear { editor.sample.stop() }
                .stopsSampleWhenBookPlays { editor.sample.stop() }
                // The saved speed or switch changed outside the editor, or the usage day by
                // another voice on the key: untouched fields follow.
                .onChange(of: config.speed, followSaved)
                .onChange(of: config.isEnabled, followSaved)
                .onChange(of: config.usageResetDay, followSaved)
                .saveFailureAlert($editor.failure)
                .cloudConsentSheet(isPresented: $editor.isAskingConsent)
                .onChange(of: isOfferingEarlierAudio) { _, isOffering in
                    if !isOffering { dismiss() }
                }
        } else {
            ContentUnavailableView("This Voice Was Removed", systemImage: "server.rack")
        }
    }

    @ToolbarContentBuilder
    private func toolbar(_ config: ConfigSummary) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                isConfirmingDiscard = true
            } label: {
                Label {
                    Text("Back")
                } icon: {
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
                // After a save that leaves the earlier settings' audio unused.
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

    private func form(_ config: ConfigSummary, _ saved: OpenAICompatibleVoiceConfig) -> some View {
        Form {
            Section {
                TextField("Name", text: $editor.draft.name)
                    .focused($isEditingName)
                    .submitLabel(.done)
            }

            OpenAICompatibleModelSection(modelName: $editor.draft.modelName, models: editor.models)

            Section {
                NavigationLink {
                    OpenAICompatibleVoiceListPage(
                        choices: $editor.draft.voiceChoices, selected: $editor.draft.voice,
                        serverVoices: editor.info?.voices)
                } label: {
                    LabeledContent("Voice", value: editor.voiceDisplayName)
                }
                VoiceSpeedRow(
                    shown: editor.draft.speed, isFixedSpeed: !editor.draft.options.sendsSpeed,
                    range: OpenAICompatibleVoiceConfig.speedRange,
                    drag: { raw in
                        editor.draft.speed = PlayerSpeedStep.dragged(
                            raw, from: editor.draft.speed, in: OpenAICompatibleVoiceConfig.speedRange)
                    },
                    step: { up in
                        editor.draft.speed = PlayerSpeedStep.stepped(
                            editor.draft.speed, up: up, in: OpenAICompatibleVoiceConfig.speedRange)
                    })
                Button {
                    Task { await editor.refresh(model) }
                } label: {
                    HStack {
                        Text("Refresh the Server's Lists")
                        Spacer(minLength: 0)
                        if editor.isRefreshing { ProgressView() }
                    }
                }
                .disabled(editor.isRefreshing)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if !editor.draft.options.sendsSpeed {
                        Text("This voice always speaks at 1×: Server Changes Speed is off in Advanced.")
                    }
                    if let failure = editor.refreshFailure {
                        FailureLabel(text: failure)
                    }
                    Text("Changing the model, voice, speed or extra fields makes new audio. Audio made before is kept as the short-term buffer.")
                }
            }

            AzureSampleSection(
                isAvailable: editor.draft.canSave, isPlaying: editor.sample.player.isPlaying,
                isLoading: editor.sample.isLoading, failure: editor.sample.failure,
                characters: editor.sampleCharacters(saved, model: model)
            ) {
                editor.toggleSample(saved, model: model)
            }

            Section {
                NavigationLink("Advanced") {
                    OpenAICompatibleAdvancedView(
                        values: $editor.draft.options, usage: (configID, $editor.draft.usageResetDay))
                }
            }

            Section {
                LabeledContent("Server", value: OpenAICompatibleText.serverName(saved.baseURL))
                if !saved.usesKey {
                    LabeledContent("API Key", value: String(localized: "Not Needed", comment: "OpenAI-compatible voice: the server takes no API key."))
                } else if config.hasKey, let keyID = config.keyID {
                    LabeledContent("API Key", value: String(localized: "Saved · ID \(keyID)", comment: "Voice editor: the key is saved; the ID is a non-secret mark that tells two keys apart."))
                } else {
                    LabeledContent("API Key") {
                        FailureValue(text: AzureSetupText.noKey)
                    }
                }
            } header: {
                Text("Account")
            } footer: {
                Text("The server and key can't be changed. To use another, add a new voice.")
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
    }

    private func followSaved() {
        if let saved = model.configs.first(where: { $0.id == configID }) { editor.draft.follow(saved) }
    }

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
}
