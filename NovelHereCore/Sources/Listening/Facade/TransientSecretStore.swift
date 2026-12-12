import Foundation
import ListeningContracts
import Synchronization
import TTSConfig

/// The setup's unsaved key, laid over the Keychain for the length of one call
/// (design-2 §7.3). `RequestFactory` reads keys from a `SecretStore` by `SecretReference`
/// and must stay the one place a keyed request is built, so a key typed in the setup goes
/// in here under a fresh reference while one call (`fetchAzureVoices`, `playSample`)
/// needs it, and leaves in a `defer` when that call ends, whatever its outcome.
///
/// Every other reference is read from and written to the store below. Nothing here is
/// written to disk, logged or printed (`ConfigSecrets` prints redacted), and
/// `references()` lists only the store below: the launch's orphan clean-up never sees a
/// transient key.
public final class TransientSecretStore: SecretStore {
    /// Where the transient references live: never a config's id (those are UUIDs or
    /// hashes of the stored JSON), so a transient key can't shadow a saved one.
    static let referencePrefix = "novelhere.transient."

    private let underlying: any SecretStore
    private let entries = Mutex<[SecretReference: ConfigSecrets]>([:])

    public init(over underlying: any SecretStore) {
        self.underlying = underlying
    }

    /// Holds `key` under a fresh reference until `release`: for the length of one call,
    /// released in the caller's `defer`.
    func hold(_ key: String) -> SecretReference {
        let reference = SecretReference(configID: Self.referencePrefix + UUID().uuidString)
        entries.withLock { $0[reference] = ConfigSecrets(primary: key) }
        return reference
    }

    func release(_ reference: SecretReference) {
        entries.withLock { $0[reference] = nil }
    }

    /// How many transient keys are held now (0 whenever no call is running).
    var transientCount: Int {
        entries.withLock { $0.count }
    }

    // MARK: SecretStore

    public func secrets(for reference: SecretReference) throws(SecretStoreError) -> ConfigSecrets? {
        if let transient = entries.withLock({ $0[reference] }) { return transient }
        return try underlying.secrets(for: reference)
    }

    public func store(_ secrets: ConfigSecrets, for reference: SecretReference) throws(SecretStoreError) {
        try underlying.store(secrets, for: reference)
    }

    public func remove(_ reference: SecretReference) throws(SecretStoreError) {
        try underlying.remove(reference)
    }

    public func references() throws(SecretStoreError) -> [SecretReference] {
        try underlying.references()
    }
}
