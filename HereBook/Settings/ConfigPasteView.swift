import Listening
import SwiftUI

/// Pasted config JSON (PLAN 5.1), parsed on the device when the user goes on, then the
/// confirmation screen pushed on the same stack. The JSON holds the key in clear text, so
/// the editor is covered whenever the app is not in front (the app switcher's snapshot is
/// taken then), is marked private, and offers no Writing Tools.
struct ConfigPasteView: View {
    /// The page opens a sheet of its own and gets a Cancel button; pushed, it has Back.
    let isSheetRoot: Bool
    /// After the confirmation saved the configs.
    let onDone: () -> Void
    /// Cancel on this page or the confirmation, or "not now" on the consent.
    let onCancel: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var text = ""
    @State private var failure: String?
    @State private var parsed: ParsedConfigImport?

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text)
                    .font(.body.monospaced())
                    .frame(minHeight: 220)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .writingToolsBehavior(.disabled)
                    .privacySensitive()
                    .overlay {
                        if scenePhase != .active {
                            Rectangle().fill(.background)
                        }
                    }
                    .accessibilityLabel("Configuration")
            } footer: {
                Text("Paste the JSON of a voice configuration. It is read on this device, and its key is sent only to the service it names.")
            }
            if let failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        }
        .navigationTitle("Paste JSON")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isSheetRoot {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Next", action: read)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .navigationDestination(item: $parsed) { parsed in
            ConfigImportConfirmationView(
                preview: parsed.preview, isSheetRoot: false, onDone: onDone, onCancel: onCancel)
        }
        .onChange(of: text) { failure = nil }
    }

    private func read() {
        do throws(ConfigImportFailure) {
            parsed = ParsedConfigImport(preview: try model.services.previewConfigImport(json: Data(text.utf8)))
        } catch {
            failure = error.message
        }
    }
}
