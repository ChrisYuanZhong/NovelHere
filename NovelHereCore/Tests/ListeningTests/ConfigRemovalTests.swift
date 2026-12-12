import Foundation
import ListeningContracts
import Storage
import Synchronization
import Testing
import TTSConfig
@testable import Listening
@testable import ListeningScheduler

/// Removing a config and the keys no config names (PLAN 5.1: the key lives in the Keychain
/// only): no key is ever left in the secret store without a config that names it, since
/// no screen could remove such a key.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ConfigRemovalTests {
    /// The secret store refuses to remove (the Keychain while it is not available): the
    /// config stays, with its key, listed and used as before, and the user is told.
    @Test func aKeyThatCannotBeRemovedKeepsItsConfig() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let row = try #require(try await rig.database.cloudConfigs.config(id: TestContent.configID))

        let next = rig.relaunched()
        var environment = next.environment
        let store = RemovalRefusingSecretStore(inner: next.secrets)
        environment.secrets = store
        let services = try await NovelHereServices.launch(environment)
        store.refusesRemoval = true
        await #expect(throws: ConfigRemovalFailure.secretRemovalFailed) {
            try await services.removeConfig(id: TestContent.configID)
        }
        #expect(try await services.database.cloudConfigs.config(id: TestContent.configID) == row)
        #expect(next.secrets.secrets(for: SecretReference(configID: TestContent.configID)) != nil)
        #expect(await services.scheduler.roster.usable.map(\.id) == [TestContent.configID])

        // Once the store removes again, so does the facade: key and row.
        store.refusesRemoval = false
        try await services.removeConfig(id: TestContent.configID)
        #expect(next.secrets.secrets(for: SecretReference(configID: TestContent.configID)) == nil)
        #expect(try await services.database.cloudConfigs.config(id: TestContent.configID) == nil)
        #expect(await services.scheduler.roster.all.isEmpty)
    }

    /// Keys whose config row is gone (an earlier installation of the app, whose database
    /// went with it; an Add Voice killed between the key and the row) are removed at launch;
    /// the keys of configs that exist stay.
    @Test func theLaunchRemovesKeysNoConfigNames() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let orphan = SecretReference(configID: "left-by-an-earlier-install")
        rig.secrets.store(ConfigSecrets(primary: "placeholder-orphan"), for: orphan)

        let next = rig.relaunched()
        try await next.launch()
        #expect(next.secrets.references() == [SecretReference(configID: TestContent.configID)])
        #expect(await next.services.scheduler.roster.usable.map(\.id) == [TestContent.configID])
    }

    /// A first launch with an empty database (the app installed again) finds only keys of
    /// configs that no longer exist, and removes all of them.
    @Test func aFreshDatabaseLeavesNoKeyBehind() async throws {
        let secrets = InMemorySecretStore(configID: "from-the-last-install", key: "placeholder-key")
        let rig = ServicesRig(secrets: secrets)
        defer { rig.removeFiles() }
        try await rig.launch()
        #expect(secrets.references().isEmpty)
    }

    /// A store that cannot be listed (before the first unlock) is left alone, and the launch
    /// goes on.
    @Test func aStoreThatCannotBeListedIsLeftAlone() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let next = rig.relaunched()
        var environment = next.environment
        environment.secrets = UnavailableSecretStore()
        _ = try await NovelHereServices.launch(environment)
        #expect(next.secrets.references() == [SecretReference(configID: TestContent.configID)])
    }
}

/// An in-memory store whose removals fail while `refusesRemoval` is set.
final class RemovalRefusingSecretStore: SecretStore {
    let inner: InMemorySecretStore
    private let refusing = Mutex(false)

    init(inner: InMemorySecretStore) {
        self.inner = inner
    }

    var refusesRemoval: Bool {
        get { refusing.withLock { $0 } }
        set { refusing.withLock { $0 = newValue } }
    }

    func secrets(for reference: SecretReference) -> ConfigSecrets? {
        inner.secrets(for: reference)
    }

    func store(_ secrets: ConfigSecrets, for reference: SecretReference) {
        inner.store(secrets, for: reference)
    }

    func remove(_ reference: SecretReference) throws(SecretStoreError) {
        if refusesRemoval { throw .unavailable(code: UnavailableSecretStore.interactionNotAllowed) }
        inner.remove(reference)
    }

    func references() -> [SecretReference] {
        inner.references()
    }
}
