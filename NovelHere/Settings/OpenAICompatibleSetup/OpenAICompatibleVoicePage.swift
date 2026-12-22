import Listening
import SwiftUI
import TTSConfig

/// An OpenAI-compatible server's setup, page 2 (decision 96): the model, the voice (from the
/// user's voice list), Play Sample and Advanced. Next checks that the server speaks with
/// this model and voice (one short sample, kept for Play Sample) before the name page.
struct OpenAICompatibleVoicePage: View {
    @Bindable var setup: OpenAICompatibleSetupModel
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            OpenAICompatibleModelSection(modelName: $setup.modelName, models: setup.models)

            Section {
                NavigationLink {
                    OpenAICompatibleVoiceListPage(
                        choices: $setup.voiceChoices, selected: $setup.voice, serverVoices: setup.info?.voices)
                } label: {
                    LabeledContent("Voice", value: setup.voiceDisplayName)
                }
            } footer: {
                // No stack around nothing: an empty one takes a footer's height.
                if setup.isCheckingVoice || setup.voiceCheckFailure != nil || !setup.options.sendsSpeed {
                    VStack(alignment: .leading, spacing: 4) {
                        if setup.isCheckingVoice {
                            Text("Checking that the server speaks with this voice…")
                        } else if let failure = setup.voiceCheckFailure {
                            FailureLabel(text: failure)
                        }
                        if !setup.options.sendsSpeed {
                            Text("This voice always speaks at 1×: Server Changes Speed is off in Advanced.")
                        }
                    }
                }
            }

            AzureSampleSection(
                isAvailable: setup.draft != nil, isPlaying: setup.sample.player.isPlaying,
                isLoading: setup.sample.isLoading, failure: setup.sample.failure,
                characters: setup.options.monthlyAllowance == .none ? nil : setup.sampleCharacters(model)
            ) {
                setup.toggleSample(model)
            }

            Section {
                NavigationLink("Advanced") {
                    OpenAICompatibleAdvancedView(values: $setup.options)
                }
            }
        }
        .disabled(setup.isCheckingVoice)
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if setup.isCheckingVoice {
                    ProgressView()
                } else {
                    Button("Next") { setup.finishVoice(model) }
                        .glassProminentButtonStyle()
                        .disabled(!setup.canFinishVoice)
                }
            }
        }
        .interactiveDismissDisabled(setup.isCheckingVoice)
        .navigationDestination(isPresented: $setup.showsNamePage) {
            OpenAICompatibleNamePage(setup: setup)
        }
        .onDisappear {
            setup.sample.stop()
            if !setup.showsNamePage { setup.cancelVoiceCheck() }
        }
        .stopsSampleWhenBookPlays { setup.sample.stop() }
    }
}

/// The Model field: typed, or picked from the server's list when it has one (speech models
/// first).
struct OpenAICompatibleModelSection: View {
    @Binding var modelName: String
    /// The server's models; empty when it doesn't list them, nil when not asked yet.
    let models: [String]?

    var body: some View {
        Section {
            HStack {
                TextField("Model", text: $modelName, prompt: Text(verbatim: "tts-1"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if let models, !models.isEmpty {
                    Menu {
                        Picker("Model", selection: $modelName) {
                            ForEach(models, id: \.self) { model in
                                Text(verbatim: model).tag(model)
                            }
                        }
                    } label: {
                        // At least 44 points wide (taken from the field, so nothing moves),
                        // and the row's height: a near miss opens the list, not the keyboard.
                        Image(systemName: "chevron.up.chevron.down")
                            .frame(minWidth: 44, alignment: .trailing)
                            .padding(.vertical, 11)
                            .contentShape(.rect)
                            .padding(.vertical, -11)
                            .accessibilityLabel(Text("Models on the Server"))
                    }
                }
            }
        } header: {
            Text("Model")
        } footer: {
            if models?.isEmpty == true {
                Text("The server doesn't list its models. Enter the name its documentation gives.")
            }
        }
    }
}

/// The voice list (decision 96): the names the server takes as `voice`, each with the name
/// NovelHere shows, which the user adds, renames, reorders and removes. The API names no
/// voices of its own, so a server's list (when it has one) or OpenAI's voices start it.
struct OpenAICompatibleVoiceListPage: View {
    @Binding var choices: [OpenAICompatibleVoiceConfig.VoiceChoice]
    @Binding var selected: String
    /// The server's own list, when it has one: "Use the Server's List" restores it.
    let serverVoices: [OpenAICompatibleVoiceConfig.VoiceChoice]?

    @State private var editing: Editing?
    @State private var nameField = ""
    @State private var displayField = ""

    /// The alert's subject: a new voice, or the one at this name.
    private enum Editing: Equatable {
        case new
        case existing(String)
    }

    var body: some View {
        List {
            Section {
                ForEach(choices, id: \.name) { choice in
                    Button {
                        selected = choice.name
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: choice.display)
                                if choice.display != choice.name {
                                    Text(verbatim: choice.name)
                                        .font(.subheadline.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                            if choice.name == selected {
                                // Not `.tint`: the button's tint is the label color.
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .tint(.primary)
                    .accessibilityAddTraits(choice.name == selected ? .isSelected : [])
                    .swipeActions(edge: .trailing) {
                        Button("Delete", systemImage: "trash", role: .destructive) { remove(choice.name) }
                            .disabled(choices.count == 1)
                        Button("Edit", systemImage: "pencil") { startEditing(choice) }
                            .tint(.blue)
                    }
                }
                .onMove { choices.move(fromOffsets: $0, toOffset: $1) }
            } footer: {
                Text("The server is sent the voice name; NovelHere shows the name you give it. Add the names your server takes.")
            }

            Section {
                Button("Add Voice Name…", systemImage: "plus") { startAdding() }
                if let serverVoices, !serverVoices.isEmpty, serverVoices != choices {
                    Button("Use the Server's List") {
                        choices = serverVoices
                        if !choices.contains(where: { $0.name == selected }) { selected = choices.first?.name ?? "" }
                    }
                }
            }
        }
        .readableWidth()
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .alert(alertTitle, isPresented: isEditing) {
            TextField("Voice Name", text: $nameField)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Shown As", text: $displayField)
            Button("Save", action: saveEditing)
                .disabled(nameField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || nameIsTaken)
            Button("Cancel", role: .cancel) { editing = nil }
        } message: {
            Text("The name the server takes, and the name NovelHere shows (optional).")
        }
    }

    private var alertTitle: Text {
        editing == .new ? Text("Add Voice Name") : Text("Edit Voice Name")
    }

    /// Another row already has the typed name: Save is off rather than replacing that row.
    private var nameIsTaken: Bool {
        let name = nameField.trimmingCharacters(in: .whitespacesAndNewlines)
        return choices.contains { $0.name == name && editing != .existing($0.name) }
    }

    private var isEditing: Binding<Bool> {
        Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })
    }

    private func startAdding() {
        nameField = ""
        displayField = ""
        editing = .new
    }

    private func startEditing(_ choice: OpenAICompatibleVoiceConfig.VoiceChoice) {
        nameField = choice.name
        displayField = choice.display == choice.name ? "" : choice.display
        editing = .existing(choice.name)
    }

    private func saveEditing() {
        let entry = OpenAICompatibleVoiceConfig.VoiceChoice(name: nameField, display: displayField)
        guard !entry.name.isEmpty, !nameIsTaken else { return }
        switch editing {
        case .existing(let old):
            if let index = choices.firstIndex(where: { $0.name == old }) { choices[index] = entry }
            if selected == old { selected = entry.name }
        case .new:
            choices.append(entry)
            selected = entry.name
        case nil:
            break
        }
        editing = nil
    }

    private func remove(_ name: String) {
        guard choices.count > 1 else { return }
        choices.removeAll { $0.name == name }
        if selected == name { selected = choices.first?.name ?? "" }
    }
}
