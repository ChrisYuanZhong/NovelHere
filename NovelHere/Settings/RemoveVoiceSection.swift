import Listening
import SwiftUI
import TTSConfig

/// Remove Voice at the end of a server voice's page, after a confirmation.
struct RemoveVoiceSection: View {
    let config: ConfigSummary
    /// The voice is gone: the page leaves.
    let onRemoved: () -> Void

    @Environment(AppModel.self) private var model
    @State private var isConfirming = false
    @State private var failure: String?

    var body: some View {
        Section {
            Button(role: .destructive) {
                isConfirming = true
            } label: {
                Text("Remove Voice", comment: "The last row of a server voice's page: removes it, after a confirmation.")
            }
                // Anchored to the button (a popover from it on an iPad).
                .confirmationDialog(
                    Text("Remove “\(config.name)”?"), isPresented: $isConfirming, titleVisibility: .visible
                ) {
                    Button("Remove", role: .destructive, action: remove)
                } message: {
                    RemoveVoiceMessage(config: config)
                }
                .saveFailureAlert($failure)
        }
    }

    private func remove() {
        Task {
            do throws(ConfigRemovalFailure) {
                try await model.services.removeConfig(id: config.id)
                onRemoved()
            } catch {
                failure = error.message
            }
        }
    }
}

/// What the confirmation of a removal says goes and stays.
struct RemoveVoiceMessage: View {
    let config: ConfigSummary

    var body: some View {
        if config.openAICompatible?.usesKey == false {
            Text("Audio already stored stays.")
        } else {
            Text("Its key is deleted from this device. Audio already stored stays.")
        }
    }
}
