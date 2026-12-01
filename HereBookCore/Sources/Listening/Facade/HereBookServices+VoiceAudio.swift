import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import Storage
import TTSConfig
import TTSPlanning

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
    /// Changes nothing. Tests only: the app imports no JSON (decision 25, PLAN 5.1), so no
    /// import confirmation asks it.
    func previewConfigImportAudio(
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
        var removed = false
        for voice in leaving where !kept.contains(where: { $0.isSameVoice(as: voice) }) {
            if let amount = try? await audioStore.removeVoice(voice, holds: holds), !amount.pieceIDs.isEmpty { removed = true }
        }
        // What the scheduler read of the stored audio is forgotten (requests-6 §5.9).
        if removed { await scheduler.storedAudioRemoved(bookID: nil) }
    }

    // MARK: - The speed popover's clear question (requests-6 decision 50)

    /// This book's short-term audio of the config's voice at speeds other than `newSpeed`:
    /// what the speed popover's question offers to clear when it closes after a change.
    /// `.complete` pieces of `bookID` in every chapter (ahead of and behind the place) whose
    /// voice is the config's at any speed (`VoiceFingerprint.isSameVoice(as:)`), except
    /// - the config at `newSpeed` and every other config at its own stored speed (a twin
    ///   config's current audio is kept; this config's stored speed is not kept, since the
    ///   new one may not be written yet);
    /// - what a download holds (downloads are never affected; when the holds can't be read,
    ///   nothing counts);
    /// - what playback has queued now.
    /// Pinned (Keep Everything) pieces count. Changes nothing.
    public func bufferedAudioAtOtherSpeeds(
        bookID: String, configID: String, newSpeed: Double
    ) async -> StoredAudioAmount {
        guard let scope = await otherSpeedsScope(configID: configID, newSpeed: newSpeed) else { return .nothing }
        let queued = coordinator.queuedPieceIDs
        return (try? await audioStore.audioAtOtherSpeeds(
            bookID: bookID, voice: scope.voice, keeping: scope.keeping, holds: scope.holds, excluding: queued)) ?? .nothing
    }

    /// Removes what `bufferedAudioAtOtherSpeeds` counts now ("Clear Buffered Audio") and
    /// tells the scheduler. Downloads are never touched. Returns what was removed.
    @discardableResult
    public func clearBufferedAudioAtOtherSpeeds(
        bookID: String, configID: String, newSpeed: Double
    ) async -> StoredAudioAmount {
        let found = await bufferedAudioAtOtherSpeeds(bookID: bookID, configID: configID, newSpeed: newSpeed)
        guard !found.pieceIDs.isEmpty, let removed = try? await audioStore.remove(ids: found.pieceIDs) else {
            return .nothing
        }
        await scheduler.storedAudioRemoved(bookID: bookID)
        return removed
    }

    /// The voice of `configID`, the fingerprints kept, and the downloads' holds; nil when the
    /// config is no cloud voice or the holds can't be read.
    private func otherSpeedsScope(
        configID: String, newSpeed: Double
    ) async -> (voice: VoiceFingerprint, keeping: Set<VoiceFingerprint>, holds: [DownloadHold])? {
        guard let configs = try? await database.cloudConfigs.all(),
              let config = configs.first(where: { $0.id == configID }), let azure = StoredConfigShape(config).azure,
              let downloads = try? await database.downloads.all() else { return nil }
        var keeping: Set<VoiceFingerprint> = [azure.atSpeed(newSpeed).fingerprint]
        for other in configs where other.id != configID {
            guard let otherAzure = StoredConfigShape(other).azure else { continue }
            keeping.insert(otherAzure.atSpeed(other.speed ?? PlaybackRate.normal).fingerprint)
        }
        return (azure.atSpeed(newSpeed).fingerprint, keeping, downloads.map(\.hold))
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
