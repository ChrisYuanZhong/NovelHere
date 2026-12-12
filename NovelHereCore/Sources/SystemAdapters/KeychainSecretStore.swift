import Foundation
import ListeningContracts
import Security
import TTSConfig

/// The `SecretStore` of the app (PLAN 5.1): one generic-password item per config, holding its
/// `ConfigSecrets` as JSON.
///
/// - Readable after the first unlock (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`):
///   a resume from the lock screen or by Siri reads the key while the phone is locked
///   (PLAN 7). "This device only" keeps the item out of iCloud Keychain and out of backups
///   restored to another device.
/// - Never synchronized (`kSecAttrSynchronizable` false).
/// - Errors carry the `OSStatus` only; nothing of the secret reaches an error or a log.
///
/// Every call goes straight to the Keychain (no cache): a key stored now is used by the next
/// request.
public struct KeychainSecretStore: SecretStore {
    /// The service every item of the app is filed under. Stored with every item: never
    /// rename it, or the keys already saved under it are lost (the app would look under the
    /// new name and find none).
    public static let appService = "com.chriszhong.NovelHere.config-secrets"

    let service: String

    /// - Parameter service: `appService` in the app; tests use a service of their own and
    ///   remove it afterward.
    public init(service: String = KeychainSecretStore.appService) {
        self.service = service
    }

    public func secrets(for reference: SecretReference) throws(SecretStoreError) -> ConfigSecrets? {
        var query = itemQuery(reference)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, let secrets = try? JSONDecoder().decode(ConfigSecrets.self, from: data)
            else { throw .corruptItem }
            return secrets
        case errSecItemNotFound:
            return nil
        default:
            throw .unavailable(code: status)
        }
    }

    public func store(_ secrets: ConfigSecrets, for reference: SecretReference) throws(SecretStoreError) {
        guard let data = try? JSONEncoder().encode(secrets) else { throw .corruptItem }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updated = SecItemUpdate(itemQuery(reference) as CFDictionary, attributes as CFDictionary)
        switch updated {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            let item = itemQuery(reference).merging(attributes) { _, new in new }
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw .unavailable(code: added) }
        default:
            throw .unavailable(code: updated)
        }
    }

    public func remove(_ reference: SecretReference) throws(SecretStoreError) {
        let status = SecItemDelete(itemQuery(reference) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw .unavailable(code: status) }
    }

    /// The accounts of the service's items (their attributes only; no secret is read).
    public func references() throws(SecretStoreError) -> [SecretReference] {
        var query = serviceQuery
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            let items = result as? [[String: Any]] ?? []
            return items.compactMap { ($0[kSecAttrAccount as String] as? String).map(SecretReference.init) }
        case errSecItemNotFound:
            return []
        default:
            throw .unavailable(code: status)
        }
    }

    /// Every item of the service, for tests that clean up after themselves. Removing none is
    /// not an error.
    func removeAll() throws(SecretStoreError) {
        let status = SecItemDelete(serviceQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw .unavailable(code: status) }
    }

    /// Every item of the service, never synchronized.
    private var serviceQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false,
        ]
    }

    /// The item of one config: the service, the config id as the account, never synchronized.
    private func itemQuery(_ reference: SecretReference) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: reference.configID,
            kSecAttrSynchronizable as String: false,
        ]
    }
}
