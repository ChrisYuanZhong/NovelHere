import Listening
import Storage
import SwiftUI
import TTSConfig

/// An OpenAI-compatible server's setup, page 1 (decision 96): the server's address and an
/// optional API key. Next asks for consent if it was never given, then checks the server
/// (its model list, and its voice list when it has one), and pushes page 2. A failure is
/// shown under the field at fault; Next is the retry.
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
                if setup.isChecking {
                    Text("Checking the server…")
                } else if let failure = setup.failure(aboutTheKey: false) {
                    FailureLabel(text: failure)
                } else {
                    Text("The API's base URL, usually ending in /v1.")
                }
            }

            Section {
                SecureField("API Key", text: $setup.key, prompt: Text("Optional"))
                    // Not a password type, as with the Azure key: Passwords doesn't offer to
                    // save it, which would sync it through iCloud Keychain.
                    .textContentType(.oneTimeCode)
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
                    if setup.sendsKeyUnencrypted {
                        FailureLabel(text: String(localized: "This address isn't https, so the key is sent unencrypted. Use it only on a network you trust.", comment: "OpenAI-compatible setup: an http address with a key."))
                    }
                    Text("The key is kept in the Keychain on this iPhone.")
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
        .interactiveDismissDisabled(setup.isChecking)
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
        .onDisappear {
            if !setup.showsVoicePage, !setup.showsConsent { setup.cancelCheck() }
        }
    }
}
