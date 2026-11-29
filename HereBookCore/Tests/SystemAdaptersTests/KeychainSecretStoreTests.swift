import Foundation
import ListeningContracts
import Security
import Testing
import TTSConfig
@testable import SystemAdapters

/// The Keychain store (PLAN 5.1) against the real Keychain, under a service of the test's own
/// that is removed afterwards. Skipped where this process may not use the Keychain (a Mac
/// test run without a usable login keychain, a simulator test bundle without a host).
@Suite(.serialized, .enabled(if: KeychainAccess.isUsable, "the Keychain cannot be written from this test process"))
struct KeychainSecretStoreTests {
    static let reference = SecretReference(configID: "hb-test-config")

    @Test func secretsRoundTripAndAreReplacedAndRemoved() throws {
        let store = KeychainAccess.makeStore()
        defer { try? store.removeAll() }
        #expect(try store.secrets(for: Self.reference) == nil)

        let first = ConfigSecrets(primary: "placeholder-one", others: [.string("placeholder-header")])
        try store.store(first, for: Self.reference)
        #expect(try store.secrets(for: Self.reference) == first)
        let second = ConfigSecrets(primary: "placeholder-two")
        try store.store(second, for: Self.reference)
        #expect(try store.secrets(for: Self.reference) == second)
        #expect(try store.secrets(for: SecretReference(configID: "another")) == nil)

        try store.remove(Self.reference)
        #expect(try store.secrets(for: Self.reference) == nil)
        try store.remove(Self.reference)
    }

    /// Each config has an item of its own: removing one leaves the other.
    @Test func configsHaveItemsOfTheirOwn() throws {
        let store = KeychainAccess.makeStore()
        defer { try? store.removeAll() }
        let other = SecretReference(configID: "hb-test-other")
        try store.store(ConfigSecrets(primary: "placeholder-a"), for: Self.reference)
        try store.store(ConfigSecrets(primary: "placeholder-b"), for: other)
        try store.remove(Self.reference)
        #expect(try store.secrets(for: other) == ConfigSecrets(primary: "placeholder-b"))
    }

    /// The references of the service's items, and of no other service's.
    @Test func theStoreListsTheReferencesItHolds() throws {
        let store = KeychainAccess.makeStore()
        let other = KeychainAccess.makeStore()
        defer {
            try? store.removeAll()
            try? other.removeAll()
        }
        #expect(try store.references().isEmpty)
        let second = SecretReference(configID: "hb-test-second")
        try store.store(ConfigSecrets(primary: "placeholder-a"), for: Self.reference)
        try store.store(ConfigSecrets(primary: "placeholder-b"), for: second)
        try other.store(ConfigSecrets(primary: "placeholder-c"), for: SecretReference(configID: "hb-test-elsewhere"))
        #expect(Set(try store.references()) == [Self.reference, second])
        try store.remove(Self.reference)
        #expect(try store.references() == [second])
    }

    /// The item is readable after the first unlock, on this device only, never synchronised.
    @Test func theItemIsKeptOnThisDeviceAfterFirstUnlock() throws {
        let store = KeychainAccess.makeStore()
        defer { try? store.removeAll() }
        try store.store(ConfigSecrets(primary: "placeholder"), for: Self.reference)
        let attributes = try #require(KeychainAccess.attributes(service: store.service, account: Self.reference.configID))
        #if os(iOS)
            #expect(attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        #endif
        #expect((attributes[kSecAttrSynchronizable as String] as? Bool ?? false) == false)
    }

    /// An item that is not `ConfigSecrets` is reported as corrupt, not as missing.
    @Test func anItemThatIsNotSecretsIsCorrupt() throws {
        let store = KeychainAccess.makeStore()
        defer { try? store.removeAll() }
        let added = SecItemAdd([
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: store.service,
            kSecAttrAccount as String: Self.reference.configID, kSecValueData as String: Data("not json".utf8),
        ] as CFDictionary, nil)
        #expect(added == errSecSuccess)
        #expect(throws: SecretStoreError.corruptItem) { try store.secrets(for: Self.reference) }
    }
}

/// Whether this process can write to the Keychain, found out once with a throwaway item.
enum KeychainAccess {
    static let isUsable: Bool = {
        let store = makeStore()
        defer { try? store.removeAll() }
        do {
            try store.store(ConfigSecrets(primary: "probe"), for: SecretReference(configID: "probe"))
            return try store.secrets(for: SecretReference(configID: "probe")) != nil
        } catch {
            return false
        }
    }()

    static func makeStore() -> KeychainSecretStore {
        KeychainSecretStore(service: "com.chrisyuanzhong.HereBook.tests.\(UUID().uuidString)")
    }

    static func attributes(service: String, account: String) -> [String: Any]? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ] as CFDictionary, &result)
        return status == errSecSuccess ? result as? [String: Any] : nil
    }
}
