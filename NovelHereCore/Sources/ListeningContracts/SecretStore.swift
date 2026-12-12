import CoreModel
import Foundation
import Synchronization
import TTSConfig

/// Names the secrets of one cloud config without holding them. It is what a
/// `SynthesisRequest` carries instead of the key, so a request can be logged, compared and
/// kept in a queue: the key itself is read from the `SecretStore` at the moment a request
/// is sent and lives only in that URLRequest.
public struct SecretReference: Hashable, Sendable, Codable, CustomStringConvertible {
    /// `StoredCloudConfig.id` of the config the secrets belong to.
    public let configID: String

    public init(configID: String) {
        self.configID = configID
    }

    public var description: String { "SecretReference(\(configID))" }
}

public enum SecretStoreError: Error, Equatable, Sendable {
    /// The store cannot be read or written right now (for the Keychain: the `OSStatus`,
    /// for example "interaction not allowed" before the first unlock).
    case unavailable(code: Int32)
    /// An item exists but is not a `ConfigSecrets` value.
    case corruptItem
}

/// Where the configs' keys live (PLAN 5.1: the Keychain, readable after the first unlock so
/// that playback with the screen locked can read them).
///
/// Implemented by the app target on the Keychain (one item per config, holding the encoded
/// `ConfigSecrets`) and by `InMemorySecretStore` for tests. Called by `AzureTTS` when a
/// request is sent, by Add Voice (store), the voice editor (read, to keep the key out of
/// the row), config deletion (remove), and at launch (`references`, to remove secrets no
/// config names any more).
///
/// Invariants:
/// - Calls are synchronous and may come from any thread.
/// - No implementation writes a secret, or anything derived from one, to a log, an error
///   or a diagnostic. `ConfigSecrets` itself prints as `<redacted>`. The one derived value
///   that may be stored is `ConfigSecrets.keyFingerprint`.
/// - `secrets(for:)` returns nil for a reference with no item; it throws only when the
///   store itself fails.
public protocol SecretStore: Sendable {
    func secrets(for reference: SecretReference) throws(SecretStoreError) -> ConfigSecrets?
    /// Replaces whatever is stored for `reference`.
    func store(_ secrets: ConfigSecrets, for reference: SecretReference) throws(SecretStoreError)
    /// Removing a reference with no item is not an error.
    func remove(_ reference: SecretReference) throws(SecretStoreError)
    /// Every reference the store holds secrets for, in no particular order.
    func references() throws(SecretStoreError) -> [SecretReference]
}

/// A `SecretStore` that forgets everything when the process ends. For tests and previews.
public final class InMemorySecretStore: SecretStore {
    private let items = Mutex<[SecretReference: ConfigSecrets]>([:])

    public init() {}

    /// A store that already holds the subscription key of one config.
    public convenience init(configID: String, key: String) {
        self.init()
        store(ConfigSecrets(primary: key), for: SecretReference(configID: configID))
    }

    public func secrets(for reference: SecretReference) -> ConfigSecrets? {
        items.withLock { $0[reference] }
    }

    public func store(_ secrets: ConfigSecrets, for reference: SecretReference) {
        items.withLock { $0[reference] = secrets }
    }

    public func remove(_ reference: SecretReference) {
        items.withLock { $0[reference] = nil }
    }

    public func references() -> [SecretReference] {
        items.withLock { Array($0.keys) }
    }
}

extension ConfigSecrets {
    /// The non-secret name of the subscription key: what usage and the rate limit are kept
    /// by (PLAN 6.5 "per subscription key", 6.6 "per key and month"). Two configs with the
    /// same key (one subscription, two voices) get the same fingerprint and so share one
    /// `UsageLedger` and one `SlidingWindowRateLimiter`.
    ///
    /// It is the only value ever used as `UsageRecordKey.keyFingerprint`, as a limiter's
    /// identity and in `Storage`'s config row. Computed by the app when it stores a key and
    /// by `Listening` when it creates ledgers and limiters. 16 hex digits of a SHA-256 over
    /// a fixed prefix and the key without surrounding white space; nil without a key. In a
    /// diagnostic it appears only through `DiagnosticLabel.hashed`.
    public var keyFingerprint: String? {
        guard let key = primary?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return nil }
        return String(StableHash.sha256Hex("novelhere.key-fingerprint.v1\n" + key).prefix(16))
    }
}
