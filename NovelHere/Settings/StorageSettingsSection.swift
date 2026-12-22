import AudioStore
import CoreModel
import Foundation
import Listening
import Storage
import SwiftUI
import TTSPlanning

/// Settings → Storage / 存储 (design-3 §7.6, §8.6): all of NovelHere's audio, so what iPhone
/// Storage shows as NovelHere's Documents & Data can be accounted for and reclaimed in the
/// app. Downloads (opens the list, where each one is deleted), Buffer Ahead and Keep
/// Behind with a confirmed Delete…, and Download Notifications.
///
/// Delete… always leaves what downloads hold, each book's resume reserve and the playing
/// book's wanted ahead window (`NovelHereServices.deleteStoredAudio`).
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
                    Text(ByteCountText.string(storage.downloads.byteCount))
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
        } header: {
            Text("Storage")
        } footer: {
            Text("iPhone Storage shows these together as NovelHere's Documents & Data.")
        }
        .followsStorageFigures()
        .saveFailureAlert($pending.failure)
        .alert("Couldn't Delete the Audio", isPresented: $deleteFailed) {
            Button("OK") {}
        } message: {
            Text("Some audio may not have been deleted. Try again.", comment: "Settings → Storage: message of the alert when Delete… failed.")
        }
    }

    /// Keep Behind or Buffer Ahead: its size and a confirmed Delete….
    private func storedAudioRow(_ audio: DeletableAudio, total: StoredAudioTotal) -> some View {
        LabeledContent {
            HStack(spacing: 12) {
                if deleting == audio {
                    ProgressView()
                } else {
                    Text(ByteCountText.string(total.byteCount))
                }
                Button {
                    confirming = audio
                } label: {
                    // 44 points tall (into the row's own margins, so nothing moves).
                    Text("Delete…")
                        .padding(.vertical, 11)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                        .padding(.vertical, -11)
                }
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
                Image(systemName: audio == .ahead ? "forward.end" : "backward.end")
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
    case ahead, behind

    var kind: StoredAudioKind {
        switch self {
        case .behind: .behind
        case .ahead: .ahead
        }
    }
}

/// Settings → Storage's words.
enum StorageText {
    static func name(of audio: DeletableAudio) -> LocalizedStringResource {
        switch audio {
        case .behind:
            LocalizedStringResource("Keep Behind")
        case .ahead:
            LocalizedStringResource("Buffer Ahead")
        }
    }

    /// The Delete… button's accessibility label, which names what it deletes.
    static func deleteLabel(of audio: DeletableAudio) -> LocalizedStringResource {
        switch audio {
        case .behind:
            LocalizedStringResource("Delete Keep Behind…", comment: "Settings → Storage: VoiceOver and Voice Control name of the Delete… button of Keep Behind.")
        case .ahead:
            LocalizedStringResource("Delete Buffer Ahead…", comment: "Settings → Storage: VoiceOver and Voice Control name of the Delete… button of Buffer Ahead.")
        }
    }

    /// The Delete… confirmation: "Delete 300 MB from Keep Behind? Downloads and the audio
    /// you're about to hear stay."
    static func confirmation(_ audio: DeletableAudio, byteCount: Int64) -> LocalizedStringResource {
        let size = ByteCountText.string(byteCount)
        switch audio {
        case .behind:
            return LocalizedStringResource(
                "Delete \(size) from Keep Behind? Downloads and the audio you're about to hear stay.",
                comment: "Settings → Storage: confirmation of Delete… for Keep Behind, with its size.")
        case .ahead:
            return LocalizedStringResource(
                "Delete \(size) from Buffer Ahead? Downloads and the audio you're about to hear stay.",
                comment: "Settings → Storage: confirmation of Delete… for Buffer Ahead, with its size.")
        }
    }
}
