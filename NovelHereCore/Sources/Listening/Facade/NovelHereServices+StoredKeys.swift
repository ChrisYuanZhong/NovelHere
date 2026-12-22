import Foundation
import ListeningContracts
import Storage
import TTSConfig

// Launch step 2: each config row names the key the secret store holds for it, and the
// store holds no key that no row names. Off the main actor: every call to the Keychain
// waits for another process.
extension NovelHereServices {
    /// The configs, each with the `keyFingerprint` of the key the `SecretStore` holds for it
    /// (nil when it holds none).
    ///
    /// The import of earlier builds stored a config's key before it wrote the row, so a
    /// process killed in between left the row naming the key before. Requests are
    /// made with the stored key, while the ledger, the limiter, the loss record, the link
    /// memory and the usage meter go by the row's fingerprint: such a row is written again
    /// with the stored key's. A row whose secrets cannot be read now (the store is not
    /// available, for example before the first unlock) or whose write fails is left as it
    /// is until the next launch.
    @concurrent
    nonisolated static func matchingStoredKeys(
        _ configs: [StoredCloudConfig], secrets: any SecretStore, repository: CloudConfigRepository
    ) async -> [StoredCloudConfig] {
        var matched: [StoredCloudConfig] = []
        for config in configs {
            matched.append(await matchingStoredKey(config, secrets: secrets, repository: repository))
        }
        return matched
    }

    /// Removes the secrets no config names: a key left by a removal that stopped between
    /// its two steps, by an Add Voice killed before its row was written, or by an earlier
    /// installation of the app (iOS keeps Keychain items when an app is deleted, the
    /// database goes). No screen could reach such a key. A store that cannot be listed or
    /// cleared now is left as it is until the next launch.
    @concurrent
    nonisolated static func removeOrphanedSecrets(keeping configs: [StoredCloudConfig], secrets: any SecretStore) async {
        let named = Set(configs.map { SecretReference(configID: $0.id) })
        guard let stored = try? secrets.references() else { return }
        for reference in stored where !named.contains(reference) {
            try? secrets.remove(reference)
        }
    }

    /// A voice of an OpenAI-compatible server that takes no key (decision 96) has no
    /// Keychain item: its row names the server's identity
    /// (`OpenAICompatibleVoiceConfig.keylessFingerprint`), which is what it is matched with.
    private nonisolated static func matchingStoredKey(
        _ config: StoredCloudConfig, secrets: any SecretStore, repository: CloudConfigRepository
    ) async -> StoredCloudConfig {
        let stored: ConfigSecrets?
        let expected: String?
        if let server = StoredConfigShape(config).openAICompatible, !server.usesKey {
            stored = nil
            expected = OpenAICompatibleVoiceConfig.keylessFingerprint(baseURL: server.baseURL)
        } else {
            do throws(SecretStoreError) {
                stored = try secrets.secrets(for: SecretReference(configID: config.id))
            } catch {
                return config
            }
            expected = stored?.keyFingerprint
        }
        guard expected != config.keyFingerprint else { return config }
        var mended = config
        mended.keyFingerprint = expected
        do throws(StorageError) {
            try await repository.update(mended, knownSecrets: stored ?? ConfigSecrets())
        } catch {
            return config
        }
        return mended
    }
}
