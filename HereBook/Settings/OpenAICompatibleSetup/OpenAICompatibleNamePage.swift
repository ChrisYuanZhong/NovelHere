import Listening
import SwiftUI
import TTSConfig

/// An OpenAI-compatible server's setup, page 3 (decision 96): the name ("Vivian ·
/// qwen3-tts-1.7b" by default), a summary of the server, model and voice, and Add.
struct OpenAICompatibleNamePage: View {
    @Bindable var setup: OpenAICompatibleSetupModel
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $setup.name)
                    .submitLabel(.done)
                    .onSubmit { setup.add(model) }
            }
            Section {
                if let baseURL = setup.info?.baseURL {
                    LabeledContent("Server", value: OpenAICompatibleText.serverName(baseURL))
                }
                LabeledContent("Model", value: setup.modelName)
                LabeledContent("Voice", value: setup.voiceDisplayName)
                LabeledContent("API Key", value: setup.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? String(localized: "Not Needed", comment: "OpenAI-compatible voice: the server takes no API key.")
                    : String(localized: "Saved in the Keychain", comment: "OpenAI-compatible setup: the key will be kept in the Keychain."))
            }
        }
        .disabled(setup.isAdding)
        .navigationTitle("Name")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if setup.isAdding {
                    ProgressView()
                } else {
                    Button("Add") { setup.add(model) }
                        .buttonStyle(.glassProminent)
                        .disabled(!setup.canAdd)
                }
            }
        }
        .interactiveDismissDisabled(setup.isAdding)
        .alert(
            "Couldn't Add the Voice",
            isPresented: Binding(get: { setup.addFailure != nil }, set: { if !$0 { setup.addFailure = nil } }),
            presenting: setup.addFailure
        ) { _ in
            Button("OK") {}
        } message: { text in
            Text(verbatim: text)
        }
    }
}
