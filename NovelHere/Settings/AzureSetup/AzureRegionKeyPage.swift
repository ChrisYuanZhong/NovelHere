import Listening
import Storage
import SwiftUI
import TTSConfig

/// The setup's page 1 (design-2 §7.2): the region and the key. Next asks for consent if it
/// was never given (nothing is sent before it), then checks the key by fetching the
/// region's voice list, and pushes page 2. A failure is shown under the field at fault;
/// Next is the retry. While the check runs the fields are disabled and the sheet can't be
/// swiped away; going back stops the check.
struct AzureRegionKeyPage: View {
    @Bindable var setup: AzureSetupModel
    @Environment(AppModel.self) private var model

    private var keyGuideTitle: LocalizedStringKey { "How to Get a Key" }

    var body: some View {
        Form {
            Section {
                Button {
                    setup.showsRegionList = true
                } label: {
                    LabeledContent("Region") {
                        HStack(spacing: 6) {
                            if let region = setup.region {
                                Text(verbatim: AzureSetupText.regionName(region))
                            }
                            Image(systemName: "chevron.forward")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(.rect)
                }
                .tint(.primary)
            } footer: {
                if let failure = setup.failure(under: .region) {
                    FailureLabel(text: failure)
                }
            }

            Section {
                // Emptied while a page covers it, so iOS never offers to save the key in
                // Passwords (design-2 §7.2; `AzureSetupModel.keyFieldText`).
                SecureField("Key", text: $setup.keyFieldText, prompt: Text("Key 1 or Key 2"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .onSubmit { setup.goOn(model) }
            } footer: {
                if case .checking(let regionName) = setup.check {
                    Text("Checking the key with \(regionName)…")
                } else if let failure = setup.failure(under: .key) {
                    FailureLabel(text: failure)
                } else {
                    Text("In the Azure portal, your Speech resource's Keys and Endpoint page shows its key and region.")
                }
            }

            Section {
                // Decision 114: our guide in English; TTS Importer's page in Chinese.
                if AzureKeyGuide.opensChineseGuide() {
                    Link(destination: AzureKeyGuide.chineseGuideURL) {
                        Label(keyGuideTitle, systemImage: "questionmark.circle")
                    }
                } else {
                    Button {
                        setup.showsKeyGuide = true
                    } label: {
                        Label(keyGuideTitle, systemImage: "questionmark.circle")
                    }
                }
            }
        }
        .disabled(setup.isChecking)
        .navigationTitle("Microsoft Azure")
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
        .navigationDestination(isPresented: $setup.showsRegionList) {
            AzureRegionList(setup: setup)
        }
        .navigationDestination(isPresented: $setup.showsConsent) {
            ConsentPage(
                agreeTitle: "Agree", context: "Checking the key sends it to Microsoft Azure.",
                onAgree: { () async throws(StorageError) in
                    try await model.giveCloudConsent()
                    setup.consentGiven(model)
                },
                onDecline: setup.consentDeclined)
        }
        .navigationDestination(isPresented: $setup.showsVoicePage) {
            AzureVoicePage(setup: setup)
        }
        .navigationDestination(isPresented: $setup.showsKeyGuide) {
            AzureKeyGuideView()
        }
        .onDisappear {
            // Going back to the provider list or the first-run screen stops a check.
            if !setup.showsVoicePage, !setup.showsConsent, !setup.showsRegionList, !setup.showsKeyGuide {
                setup.cancelCheck()
            }
        }
    }
}

/// A failure under a field: the warning sign and the message (design-2 §7.2).
struct FailureLabel: View {
    let text: String

    var body: some View {
        Label {
            Text(verbatim: text)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }
}

/// A failure as a form row's value (`LabeledContent`): the warning sign and the message.
///
/// Not a `Label`: in a `Form` on iOS 26 and later, `LabeledContent` measures a `Label` value
/// as if its text wrapped one character per line yet lays it out beside the title, so the
/// row grows about two screens tall with the text at its top. Plain views take the usual
/// path: when the message doesn't fit beside the title it goes under it.
struct FailureValue: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(verbatim: text)
        }
    }
}
