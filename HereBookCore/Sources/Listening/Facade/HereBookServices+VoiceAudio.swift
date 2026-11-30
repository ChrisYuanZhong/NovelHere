import AudioStore
import CoreModel
import Foundation
import Storage
import TTSConfig

// What re-importing a config with another voice, or editing its voice, costs in stored
// audio (PLAN 6.2: a piece becomes invalid when the voice changes; 5.5: stored audio is
// tagged with the voice, never the key). A voice is matched at every speed
// (`VoiceFingerprint.isSameVoice(as:)`, design-2 §1.8): one voice's audio at any speed is
// that voice's audio. Audio a download holds is never counted or removed with its voice
// (design-3 §7.2).
extension HereBookServices {
    /// What committing `preview` (all of it, or the configs in `ids`) would leave unused of
    /// the stored audio: the audio of each voice a config imported again has now and not in
    /// the file, when no other config has that voice either (`AudioStore.audio(of:)`).
    /// Changes nothing. The import confirmation shows it and offers to keep the old audio.
    public func previewConfigImportAudio(
        _ preview: ConfigImportPreview, ids: Set<String>? = nil
    ) async throws(AudioStoreError) -> StoredAudioAmount {
        try await audioSize(ofVoices: Self.voicesLeaving(storedConfigs, importing: preview.configs(in: ids)))
    }

    /// The stored audio of `voices`, each at every speed (`AudioStore.audio(of:)`): what
    /// the editor's earlier-audio row shows after a change of the voice (design-2 §8.4).
    /// Changes nothing.
    public func audioSize(ofVoices voices: [VoiceFingerprint]) async throws(AudioStoreError) -> StoredAudioAmount {
        // Audio a download holds is never removed with its voice (design-3 §7.2), so it is
        // not counted either.
        let holds = (try? await database.downloads.all())?.map(\.hold) ?? []
        var total = StoredAudioAmount.nothing
        var counted: [VoiceFingerprint] = []
        for voice in voices where !counted.contains(where: { $0.isSameVoice(as: voice) }) {
            counted.append(voice)
            total.add(try await audioStore.audio(of: voice, holds: holds))
        }
        return total
    }

    /// Removes the audio of the voices in `leaving`, each at every speed, that no config
    /// has now (`AudioStore.removeVoice`): after a commit with `discardingUnusedAudio`, and
    /// the editor's "Delete…" of the earlier audio (design-2 §8.4). Audio that cannot be
    /// removed now stays, as if it had been kept.
    public func discardAudio(ofVoices leaving: [VoiceFingerprint]) async {
        // Without the downloads' holds nothing can be known safe to remove (design-3 §7.2:
        // a voice change never deletes a download).
        guard !leaving.isEmpty, let configs = try? await database.cloudConfigs.all(),
              let downloads = try? await database.downloads.all() else { return }
        let holds = downloads.map(\.hold)
        let kept = configs.compactMap { StoredConfigShape($0).azure?.fingerprint }
        for voice in leaving where !kept.contains(where: { $0.isSameVoice(as: voice) }) {
            _ = try? await audioStore.removeVoice(voice, holds: holds)
        }
    }

    /// The voices of `stored` configs that `importing` replaces with another voice and that
    /// no config has once they are saved.
    static func voicesLeaving(
        _ stored: [StoredCloudConfig], importing: [ImportedCloudConfig]
    ) -> [VoiceFingerprint] {
        let replaced = Set(importing.map(\.id))
        let after = stored.filter { !replaced.contains($0.id) }.compactMap { StoredConfigShape($0).azure?.fingerprint }
            + importing.compactMap { $0.azure?.fingerprint }
        var leaving: [VoiceFingerprint] = []
        for config in stored where replaced.contains(config.id) {
            guard let voice = StoredConfigShape(config).azure?.fingerprint,
                  !after.contains(where: { $0.isSameVoice(as: voice) }),
                  !leaving.contains(where: { $0.isSameVoice(as: voice) }) else { continue }
            leaving.append(voice)
        }
        return leaving
    }
}

extension ConfigImportPreview {
    /// The configs of the file a commit saves: all of them, or those in `ids`, in the
    /// file's order.
    func configs(in ids: Set<String>?) -> [ImportedCloudConfig] {
        configs.filter { ids?.contains($0.id) ?? true }
    }
}
