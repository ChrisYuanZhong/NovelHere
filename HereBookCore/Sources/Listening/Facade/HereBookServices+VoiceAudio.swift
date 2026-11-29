import AudioStore
import CoreModel
import Foundation
import Storage
import TTSConfig

// What re-importing a config with another voice costs in stored audio, before it takes
// effect (PLAN 6.2: a piece becomes invalid when the voice changes; 5.5: stored audio is
// tagged with the voice, never the key).
extension HereBookServices {
    /// What committing `preview` (all of it, or the configs in `ids`) would leave unused of
    /// the stored audio: the audio of each voice a config imported again has now and not in
    /// the file, when no other config has that voice either (`AudioStore.audio(of:)`).
    /// Changes nothing. The import confirmation shows it and offers to keep the old audio.
    public func previewConfigImportAudio(
        _ preview: ConfigImportPreview, ids: Set<String>? = nil
    ) async throws(AudioStoreError) -> StoredAudioAmount {
        var total = StoredAudioAmount.nothing
        for voice in Self.voicesLeaving(storedConfigs, importing: preview.configs(in: ids)) {
            total.add(try await audioStore.audio(of: voice))
        }
        return total
    }

    /// After a commit with `discardingUnusedAudio`: removes the audio of the voices in
    /// `leaving` that no config has now (`AudioStore.removeVoice`). Audio that cannot be
    /// removed now stays, as if it had been kept.
    func discardAudio(ofVoices leaving: [VoiceFingerprint]) async {
        guard !leaving.isEmpty, let configs = try? await database.cloudConfigs.all() else { return }
        let kept = Set(configs.compactMap { StoredConfigShape($0).azure?.fingerprint })
        for voice in leaving where !kept.contains(voice) {
            _ = try? await audioStore.removeVoice(voice)
        }
    }

    /// The voices of `stored` configs that `importing` replaces with another voice and that
    /// no config has once they are saved.
    static func voicesLeaving(
        _ stored: [StoredCloudConfig], importing: [ImportedCloudConfig]
    ) -> [VoiceFingerprint] {
        let replaced = Set(importing.map(\.id))
        let after = Set(
            stored.filter { !replaced.contains($0.id) }.compactMap { StoredConfigShape($0).azure?.fingerprint }
                + importing.compactMap { $0.azure?.fingerprint })
        var leaving: [VoiceFingerprint] = []
        for config in stored where replaced.contains(config.id) {
            guard let voice = StoredConfigShape(config).azure?.fingerprint, !after.contains(voice),
                  !leaving.contains(voice) else { continue }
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
