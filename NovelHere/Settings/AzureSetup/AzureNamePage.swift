import Listening
import SwiftUI
import TTSConfig

/// The setup's page 3 (design-2 §7.7): the name, "Microsoft Azure <voice>" by default, a
/// summary of region and voice, and Add. A failure keeps the sheet, so nothing typed is
/// lost. No haptics: success closes the setup, and a failure is an alert.
struct AzureNamePage: View {
    @Bindable var setup: AzureSetupModel
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $setup.name)
                    .submitLabel(.done)
                    .onSubmit { setup.add(model) }
            }
            Section {
                if let region = setup.region {
                    LabeledContent("Region", value: AzureSetupText.regionNameAndID(id: region.id))
                }
                if let voice = setup.voice {
                    LabeledContent("Voice", value: AzureSetupText.voiceName(voice))
                }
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
