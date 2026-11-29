import AudioStore
import Listening
import Storage
import SwiftUI

/// The import confirmation (PLAN 5.1): the file's configs with checkboxes (the supported
/// ones chosen), what replacing a config's voice does to stored audio ("保留旧音频",
/// PLAN 6.2), and the consent before the first config that could reach the cloud is saved
/// (PLAN 14).
///
/// Declining the consent here saves nothing: the import is what would send text, so it
/// waits for the agreement. Saving the configs anyway would make the model ask for the
/// consent again at once, as it does whenever a usable config appears without it.
struct ConfigImportConfirmationView: View {
    let preview: ConfigImportPreview
    /// The screen opens a sheet of its own and gets a Cancel button; pushed, it has Back.
    let isSheetRoot: Bool
    let onDone: () -> Void
    /// Cancel, or "not now" on the consent: nothing is saved.
    let onCancel: () -> Void

    @Environment(AppModel.self) private var model
    @State private var selection: Set<String>
    /// What the chosen configs would leave unused of the stored audio; nil until known.
    @State private var unusedAudio: StoredAudioAmount?
    @State private var keepsOldAudio = true
    @State private var isAskingConsent = false
    @State private var isSaving = false
    @State private var failure: ConfigImportFailure?

    init(
        preview: ConfigImportPreview, isSheetRoot: Bool, onDone: @escaping () -> Void, onCancel: @escaping () -> Void
    ) {
        self.preview = preview
        self.isSheetRoot = isSheetRoot
        self.onDone = onDone
        self.onCancel = onCancel
        _selection = State(initialValue: Set(preview.candidates.filter { $0.unsupportedReason == nil }.map(\.id)))
    }

    var body: some View {
        Form {
            Section {
                ForEach(preview.candidates) { candidate in
                    ConfigCandidateRow(candidate: candidate, isSelected: isSelected(candidate.id))
                }
            } footer: {
                Text("Keys are kept in the Keychain on this device and sent only to the host shown.")
            }
            if let unusedAudio, unusedAudio.byteCount > 0 {
                OldAudioSection(amount: unusedAudio, keepsOldAudio: $keepsOldAudio)
            }
            if let failure {
                failureSection(failure)
            }
        }
        .navigationTitle("Import")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isSheetRoot {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                if isSaving {
                    ProgressView()
                } else {
                    Button("Save", action: importChosen)
                        .disabled(selection.isEmpty)
                }
            }
        }
        .navigationBarBackButtonHidden(isSaving)
        .task(id: selection) {
            unusedAudio = try? await model.services.previewConfigImportAudio(preview, ids: selection)
        }
        .navigationDestination(isPresented: $isAskingConsent) {
            ConsentPage(agreeTitle: "Agree and Save", onAgree: agreeAndImport, onDecline: onCancel)
        }
    }

    private func isSelected(_ id: String) -> Binding<Bool> {
        Binding(
            get: { selection.contains(id) },
            set: { chosen in
                if chosen { selection.insert(id) } else { selection.remove(id) }
                failure = nil
            })
    }

    @ViewBuilder
    private func failureSection(_ failure: ConfigImportFailure) -> some View {
        Section {
            Label(failure.message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            if case .suspectedSecret = failure {
                Button("Import Without Those Values") {
                    Task { await commit(removingSuspectedSecrets: true) }
                }
                .disabled(isSaving)
            }
        }
    }

    /// A chosen config could reach the cloud once saved: supported, and with a key from the
    /// file or kept from the config it replaces.
    private var needsConsent: Bool {
        model.cloudConsent == nil
            && preview.candidates.contains {
                selection.contains($0.id) && $0.unsupportedReason == nil && ($0.hasKey || $0.replacesExisting)
            }
    }

    private func importChosen() {
        if needsConsent {
            isAskingConsent = true
        } else {
            Task { await commit(removingSuspectedSecrets: false) }
        }
    }

    /// The consent page's agree button. The configs are saved once the model shows the
    /// consent, so that their arrival does not ask for it again.
    private func agreeAndImport() async throws(StorageError) {
        try await model.giveCloudConsent()
        await PendingChanges.untilMirrored { model.cloudConsent != nil }
        isAskingConsent = false
        await commit(removingSuspectedSecrets: false)
    }

    private func commit(removingSuspectedSecrets: Bool) async {
        isSaving = true
        defer { isSaving = false }
        failure = nil
        let discards = !keepsOldAudio && (unusedAudio?.byteCount ?? 0) > 0
        do throws(ConfigImportFailure) {
            try await model.services.commitConfigImport(
                preview, ids: selection, removingSuspectedSecrets: removingSuspectedSecrets,
                discardingUnusedAudio: discards)
            onDone()
        } catch {
            failure = error
        }
    }
}

/// The stored-audio effect of a re-imported config with another voice, and the choice to
/// keep that audio (PLAN 6.2 "保留旧音频": it plays again once a config has that voice
/// again) or delete it.
private struct OldAudioSection: View {
    let amount: StoredAudioAmount
    @Binding var keepsOldAudio: Bool

    var body: some View {
        Section {
            Picker("Old Audio", selection: $keepsOldAudio) {
                Text("Keep Old Audio").tag(true)
                Text("Delete Old Audio").tag(false)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("Stored Audio")
        } footer: {
            Text("The new configuration uses another voice. \(size) of audio stored for the old voice (\(duration)) would no longer be played. Kept audio plays again if a configuration uses that voice again.")
        }
    }

    private var size: String {
        amount.byteCount.formatted(.byteCount(style: .file))
    }

    private var duration: String {
        Duration.seconds(amount.seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}
