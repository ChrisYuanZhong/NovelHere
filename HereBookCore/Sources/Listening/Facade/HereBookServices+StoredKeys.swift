import Foundation
import ListeningContracts
import Storage
import TTSConfig

// Launch step 2: each config row names the key the secret store holds for it.
extension HereBookServices {
    /// The configs, each with the `keyFingerprint` of the key the `SecretStore` holds for it
    /// (nil when it holds none).
    ///
    /// A commit stores a config's secrets before it writes the row (`commitConfigImport`),
    /// so a process killed in between leaves the row naming the key before. Requests are
    /// made with the stored key, while the ledger, the limiter, the loss record, the link
    /// memory and the usage meter go by the row's fingerprint: such a row is written again
    /// with the stored key's. A row whose secrets cannot be read now (the store is not
    /// available, for example before the first unlock) or whose write fails is left as it
    /// is until the next launch.
    static func matchingStoredKeys(
        _ configs: [StoredCloudConfig], secrets: any SecretStore, repository: CloudConfigRepository
    ) async -> [StoredCloudConfig] {
        var matched: [StoredCloudConfig] = []
        for config in configs {
            matched.append(await matchingStoredKey(config, secrets: secrets, repository: repository))
        }
        return matched
    }

    private static func matchingStoredKey(
        _ config: StoredCloudConfig, secrets: any SecretStore, repository: CloudConfigRepository
    ) async -> StoredCloudConfig {
        let stored: ConfigSecrets?
        do throws(SecretStoreError) {
            stored = try secrets.secrets(for: SecretReference(configID: config.id))
        } catch {
            return config
        }
        guard stored?.keyFingerprint != config.keyFingerprint else { return config }
        var mended = config
        mended.keyFingerprint = stored?.keyFingerprint
        do throws(StorageError) {
            try await repository.update(mended, knownSecrets: stored ?? ConfigSecrets())
        } catch {
            return config
        }
        return mended
    }
}
