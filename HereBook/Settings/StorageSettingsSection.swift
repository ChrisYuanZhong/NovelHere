import AudioStore
import CoreModel
import Foundation
import Listening
import Storage
import SwiftUI
import TTSPlanning

/// Settings → Storage / 存储 (design-3 §7.6, §8.6): all of HereBook's audio, so what iPhone
/// Storage shows as HereBook's Documents & Data can be accounted for and reclaimed in the
/// app. Downloads (opens the list, where each one is deleted), Kept Audio and Other Stored
/// Audio with a confirmed Delete…, Download Notifications, and the signing line when the
/// build has a development profile.
///
/// Delete… always leaves what downloads hold, each book's resume reserve and the playing
/// book's wanted ahead window (`HereBookServices.deleteStoredAudio`).
struct StorageSettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var pending = PendingChanges()
    /// The audio whose Delete… is being confirmed.
    @State private var confirming: DeletableAudio?
    /// A Delete… under way.
    @State private var deleting: DeletableAudio?
    @State private var deleteFailed = false

    var body: some View {
        let downloads = model.downloads
        let storage = downloads.storage
        Section {
            NavigationLink {
                DownloadsView()
            } label: {
                LabeledContent {
                    Text(StorageText.size(storage.downloads.byteCount))
                } label: {
                    Label("Downloads", systemImage: "arrow.down.circle")
                }
            }
            ForEach(DeletableAudio.allCases, id: \.self) { audio in
                storedAudioRow(audio, total: storage.total(of: audio.kind))
            }
            Toggle(isOn: pending.setting(ListeningSettings.downloadNotifications, in: model) { $0.downloadNotifications }) {
                Label("Download Notifications", systemImage: "bell")
            }
            if ProvisioningExpiry.current != nil {
                ProvisioningExpiryLine()
            }
        } header: {
            Text("Storage")
        } footer: {
            Text("iPhone Storage shows these together as HereBook's Documents & Data.")
        }
        .task { await downloads.refreshStorage() }
        .saveFailureAlert($pending.failure)
        .alert("Couldn't Delete the Audio", isPresented: $deleteFailed) {
            Button("OK") {}
        }
    }

    /// Kept Audio or Other Stored Audio: its size and a confirmed Delete….
    private func storedAudioRow(_ audio: DeletableAudio, total: StoredAudioTotal) -> some View {
        LabeledContent {
            HStack(spacing: 12) {
                if deleting == audio {
                    ProgressView()
                } else {
                    Text(StorageText.size(total.byteCount))
                }
                Button("Delete…") { confirming = audio }
                    .buttonStyle(.borderless)
                    // Two rows have a Delete…: VoiceOver and Voice Control name which.
                    .accessibilityLabel(Text(StorageText.deleteLabel(of: audio)))
                    .disabled(total.byteCount == 0 || deleting != nil)
                    .confirmationDialog(
                        Text(StorageText.confirmation(audio, byteCount: total.byteCount)),
                        isPresented: Binding(get: { confirming == audio }, set: { if !$0 { confirming = nil } }),
                        titleVisibility: .visible
                    ) {
                        Button("Delete", role: .destructive) { delete(audio) }
                        Button("Cancel", role: .cancel) {}
                    }
            }
        } label: {
            Label {
                Text(StorageText.name(of: audio))
            } icon: {
                Image(systemName: audio == .kept ? "pin" : "waveform")
            }
        }
    }

    private func delete(_ audio: DeletableAudio) {
        deleting = audio
        Task {
            do throws(AudioStoreError) {
                try await model.services.deleteStoredAudio(audio.kind)
            } catch {
                deleteFailed = true
            }
            await model.downloads.refreshStorage()
            deleting = nil
        }
    }
}

/// The two kinds of stored audio Settings → Storage deletes (downloads are deleted one by
/// one in their list).
enum DeletableAudio: CaseIterable {
    case kept, other

    var kind: StoredAudioKind {
        switch self {
        case .kept: .kept
        case .other: .other
        }
    }
}

/// Settings → Storage's words.
enum StorageText {
    static func name(of audio: DeletableAudio) -> LocalizedStringResource {
        switch audio {
        case .kept:
            LocalizedStringResource("Kept Audio", comment: "Settings → Storage: audio kept with Keep Everything that no download holds.")
        case .other:
            LocalizedStringResource("Other Stored Audio", comment: "Settings → Storage: the short-term ahead buffer and the audio Keep Behind keeps.")
        }
    }

    /// The Delete… button's accessibility label, which names what it deletes.
    static func deleteLabel(of audio: DeletableAudio) -> LocalizedStringResource {
        switch audio {
        case .kept:
            LocalizedStringResource("Delete Kept Audio…", comment: "Settings → Storage: VoiceOver and Voice Control name of the Delete… button of Kept Audio.")
        case .other:
            LocalizedStringResource("Delete Other Stored Audio…", comment: "Settings → Storage: VoiceOver and Voice Control name of the Delete… button of Other Stored Audio.")
        }
    }

    static func size(_ byteCount: Int64) -> String {
        ByteCountText.string(byteCount)
    }

    /// The Delete… confirmation: "Delete 300 MB of kept audio? Downloads and the audio
    /// you're about to hear stay."
    static func confirmation(_ audio: DeletableAudio, byteCount: Int64) -> LocalizedStringResource {
        let size = size(byteCount)
        switch audio {
        case .kept:
            return LocalizedStringResource(
                "Delete \(size) of kept audio? Downloads and the audio you're about to hear stay.",
                comment: "Settings → Storage: confirmation of Delete… for Kept Audio, with its size.")
        case .other:
            return LocalizedStringResource(
                "Delete \(size) of other stored audio? Downloads and the audio you're about to hear stay.",
                comment: "Settings → Storage: confirmation of Delete… for Other Stored Audio, with its size.")
        }
    }
}
