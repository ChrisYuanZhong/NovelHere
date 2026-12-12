import Listening
import SwiftUI

/// A saved voice this build can't use or edit (design-2 §7.1, §7.8): a configuration of a
/// shape v1 doesn't support, imported on an earlier build. Its details, read-only, with why
/// it can't be used, and Remove.
struct UnsupportedConfigView: View {
    let configID: String

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var isConfirmingRemoval = false
    @State private var failure: String?

    var body: some View {
        if let config = model.configs.first(where: { $0.id == configID }) {
            Form {
                Section {
                    LabeledContent("Name", value: config.name)
                    LabeledContent("Voice", value: config.voice ?? "–")
                    LabeledContent("Host", value: config.host ?? "–")
                } footer: {
                    if let warning = config.warning {
                        FailureLabel(text: warning)
                    }
                }
                Section {
                    Button("Remove", role: .destructive) { isConfirmingRemoval = true }
                        // Anchored to the button (a popover from it on an iPad).
                        .confirmationDialog(
                            Text("Remove “\(config.name)”?"), isPresented: $isConfirmingRemoval, titleVisibility: .visible
                        ) {
                            Button("Remove", role: .destructive) { remove(config) }
                        } message: {
                            Text("Its key is deleted from this device. Audio already stored stays.")
                        }
                }
            }
            .readableWidth()
            .navigationTitle(config.name)
            .navigationBarTitleDisplayMode(.inline)
            .saveFailureAlert($failure)
        } else {
            ContentUnavailableView("This Voice Was Removed", systemImage: "server.rack")
        }
    }

    private func remove(_ config: ConfigSummary) {
        Task {
            do throws(ConfigRemovalFailure) {
                try await model.services.removeConfig(id: config.id)
                dismiss()
            } catch {
                failure = error.message
            }
        }
    }
}
