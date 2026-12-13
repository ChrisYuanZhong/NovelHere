import Listening
import Storage
import SwiftUI
import TTSConfig

/// An OpenAI-compatible server's setup, page 1 (decision 96): the server's address and an
/// optional API key. Next asks for consent if it was never given, then checks the server
/// (its model list, and its voice list when it has one), and pushes page 2. A failure is
/// shown under the field at fault; Next is the retry. Under the key, What's an
/// OpenAI-Compatible Server? pushes the server guide (decision 124).
struct OpenAICompatibleServerPage: View {
    @Bindable var setup: OpenAICompatibleSetupModel
    @Environment(AppModel.self) private var model
    @FocusState private var focusedField: Field?

    private enum Field {
        case address
        case key
    }

    var body: some View {
        Form {
            Section {
                TextField("Address", text: $setup.address, prompt: Text(verbatim: "https://api.example.com/v1"))
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .address)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .key }
            } header: {
                Text("Server")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if setup.isChecking {
                        Text("Checking the server…")
                    } else if let failure = setup.failure(aboutTheKey: false) {
                        FailureLabel(text: failure)
                    } else {
                        Text("The API's base URL, usually ending in /v1.")
                    }
                    if let warning = setup.unencryptedWarning {
                        FailureLabel(text: warning)
                    }
                }
            }

            Section {
                // Emptied while a page covers it, so iOS never offers to save the key in
                // Passwords (`OpenAICompatibleSetupModel.keyFieldText`).
                SecureField("API Key", text: $setup.keyFieldText, prompt: Text("Optional"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .key)
                    .submitLabel(.next)
                    .onSubmit { setup.goOn(model) }
            } header: {
                Text("API Key")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let failure = setup.failure(aboutTheKey: true) {
                        FailureLabel(text: failure)
                    }
                    Text("The key is kept in the Keychain on this iPhone.")
                }
            }

            Section {
                Button {
                    setup.showsGuide = true
                } label: {
                    Label {
                        Text(OpenAICompatibleGuide.rowTitle)
                    } icon: {
                        Image(systemName: "questionmark.circle")
                    }
                }
            }
        }
        .disabled(setup.isChecking)
        .navigationTitle("OpenAI-Compatible")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if setup.isChecking {
                    ProgressView()
                } else {
                    Button("Next") { setup.goOn(model) }
                        .buttonStyle(.glassProminent)
                        .disabled(!setup.canGoOn)
                }
            }
        }
        .interactiveDismissDisabled(setup.isChecking || setup.keyFieldHoldsKey)
        .navigationDestination(isPresented: $setup.showsConsent) {
            ConsentPage(
                agreeTitle: "Agree",
                context: setup.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? nil : "Checking the server sends your API key to it.",
                onAgree: { () async throws(StorageError) in
                    try await model.giveCloudConsent()
                    setup.consentGiven(model)
                },
                onDecline: setup.consentDeclined)
        }
        .navigationDestination(isPresented: $setup.showsVoicePage) {
            OpenAICompatibleVoicePage(setup: setup)
        }
        .navigationDestination(isPresented: $setup.showsGuide) {
            OpenAICompatibleGuideView()
        }
        .onDisappear {
            if !setup.showsVoicePage, !setup.showsConsent, !setup.showsGuide { setup.cancelCheck() }
        }
    }
}
