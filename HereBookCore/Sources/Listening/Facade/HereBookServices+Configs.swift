import CoreModel
import Foundation
import ListeningContracts
import ListeningScheduler
import ListeningShared
import Storage
import TTSConfig
import TTSControl

// Cloud configs (PLAN 5): import, edits, the list with its state, and the push to the
// scheduler after every change.
extension HereBookServices {
    // MARK: - Import (PLAN 5.1)

    /// Parses pasted iReadNote JSON (PLAN 5.1); nothing is saved yet.
    public func previewConfigImport(json: Data) throws(ConfigImportFailure) -> ConfigImportPreview {
        let configs: [ImportedCloudConfig]
        do throws(TTSConfigImportError) {
            configs = try TTSConfigImporter.importConfigs(from: json)
        } catch {
            throw switch error {
            case .invalidJSON: .invalidJSON
            case .notObjectOrArray: .notObjectOrArray
            case .noConfigs: .noConfigs
            }
        }
        let existing = Set(storedConfigs.map(\.id))
        return ConfigImportPreview(
            candidates: configs.map { ConfigImportCandidate($0, existingIDs: existing) }, configs: configs)
    }

    /// Reads and parses a picked `.json` file; nothing is saved yet. A security-scoped URL
    /// from the file importer must be opened for access by the caller.
    public func previewConfigImport(fileAt url: URL) throws(ConfigImportFailure) -> ConfigImportPreview {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw .unreadableFile
        }
        return try previewConfigImport(json: data)
    }

    /// Saves the confirmed configs in the file's order (all of them, or those in `ids`):
    /// for each, its secrets to the `SecretStore` under `SecretReference(configID:)`, then
    /// its redacted JSON to Storage with the key's `ConfigSecrets.keyFingerprint` and the
    /// secrets as `knownSecrets`, at the end of the list or in place of a config with the
    /// same id; then the scheduler's configs. Returns the ids saved.
    ///
    /// - A config imported again (`replacesExisting`) gets the file's name, JSON and key and
    ///   keeps what the user set on it (enabled, tier, request size, limits, reset day). A
    ///   file without a key for it keeps the stored key.
    /// - When Storage refuses a config (`.unredactedSecret`) its secrets are put back as
    ///   they were and `.suspectedSecret` is thrown, unless `removingSuspectedSecrets`: then
    ///   it is saved as `StoredCloudConfig.removingSuspectedSecrets`.
    /// - A failure stops at its config; those before it stay saved and are pushed.
    /// - A config imported again with another voice leaves the old voice's audio unused
    ///   when no other config has that voice (`previewConfigImportAudio` says how much).
    ///   It stays ("保留旧音频": played again once a config has the voice again, evicted by
    ///   retention in time) unless `discardingUnusedAudio`: then it is removed after the
    ///   configs are saved and pushed.
    @discardableResult
    public func commitConfigImport(
        _ preview: ConfigImportPreview, ids: Set<String>? = nil, removingSuspectedSecrets: Bool = false,
        discardingUnusedAudio: Bool = false
    ) async throws(ConfigImportFailure) -> [String] {
        let chosen = preview.configs(in: ids)
        let leaving = discardingUnusedAudio ? Self.voicesLeaving(storedConfigs, importing: chosen) : []
        var saved: [String] = []
        do throws(ConfigImportFailure) {
            for imported in chosen {
                try await save(imported, removingSuspectedSecrets: removingSuspectedSecrets)
                saved.append(imported.id)
            }
        } catch {
            await pushConfigs()
            await discardAudio(ofVoices: leaving)
            throw error
        }
        await pushConfigs()
        await discardAudio(ofVoices: leaving)
        return saved
    }

    private func save(_ imported: ImportedCloudConfig, removingSuspectedSecrets: Bool) async throws(ConfigImportFailure) {
        let existing: StoredCloudConfig?
        do throws(StorageError) {
            existing = try await database.cloudConfigs.config(id: imported.id)
        } catch {
            throw .storage(error)
        }
        let secrets = imported.secrets
        var keeper = SecretKeeper(store: environment.secrets, reference: SecretReference(configID: imported.id))
        var fingerprint = existing?.keyFingerprint
        if !secrets.isEmpty {
            try keeper.replace(with: secrets)
            fingerprint = secrets.keyFingerprint
        }
        let fresh = StoredCloudConfig(imported, keyFingerprint: fingerprint)
        let row = existing?.replaced(by: fresh) ?? fresh
        do throws(StorageError) {
            do throws(StorageError) {
                try await write(row, isNew: existing == nil, knownSecrets: secrets)
            } catch .unredactedSecret where removingSuspectedSecrets {
                try await write(
                    row.removingSuspectedSecrets(knownSecrets: secrets), isNew: existing == nil, knownSecrets: secrets)
            }
        } catch {
            keeper.restore()
            throw error == .unredactedSecret ? .suspectedSecret(configID: imported.id) : .storage(error)
        }
    }

    private func write(_ config: StoredCloudConfig, isNew: Bool, knownSecrets: ConfigSecrets) async throws(StorageError) {
        if isNew {
            try await database.cloudConfigs.insert(config, knownSecrets: knownSecrets)
        } else {
            try await database.cloudConfigs.update(config, knownSecrets: knownSecrets)
        }
    }

    // MARK: - The list (PLAN 5.4)

    /// The configs in the user's order with their state: now and after every change of the
    /// list or of the scheduler's view (`SchedulerEvent.link`).
    public func configs() -> AsyncStream<[ConfigSummary]> {
        let stored = storage.lasting { [repository = database.cloudConfigs] in repository.observe() }
        let scheduler = scheduler
        return CombinedStream.make(
            ConfigsFold(),
            sources: [
                { update in
                    for await list in stored { update { $0.stored = list } }
                },
                { update in
                    for await event in await scheduler.events() {
                        if case .link(let link) = event { update { $0.link = link } }
                    }
                },
            ],
            output: { fold in fold.stored.map { list in list.map { ConfigSummary($0, link: fold.link) } } })
    }

    public func setConfigEnabled(_ isEnabled: Bool, id: String) async throws(StorageError) {
        try await editConfig(id) { $0.isEnabled = isEnabled }
    }

    /// PLAN 5.3: free F0 / paid S0 / unknown. Tests set it so; the editor saves it with the
    /// rest of its draft (`saveAzureVoice`).
    func setConfigTier(_ tier: ConfigTier, id: String) async throws(StorageError) {
        try await editConfig(id) { $0.tier = tier }
    }

    /// "每次请求字数" for one config (clamped to `RequestSize.range`); nil returns to the
    /// config's own default. Tests set it so; the editor saves it with its draft.
    func setConfigRequestSize(_ size: Int?, id: String) async throws(StorageError) {
        try await editConfig(id) { $0.requestSize = size.map(RequestSize.clamped) }
    }

    /// "First Request" (首次请求, design-2 §2.1) for one config, clamped to
    /// `FirstRequestSize.range`; nil returns to `FirstRequestSize.defaultCharacters`. In use
    /// it is never more than the later size (`ConfigSummary.effectiveRequestSize`). Tests
    /// set it so; the editor saves it with its draft.
    func setConfigFirstRequestSize(_ size: Int?, id: String) async throws(StorageError) {
        try await editConfig(id) { $0.firstRequestSize = size.map(FirstRequestSize.clamped) }
    }

    /// The user's order, primary first (PLAN 5.4).
    public func reorderConfigs(_ ids: [String]) async throws(StorageError) {
        try await database.cloudConfigs.reorder(ids)
        await pushConfigs()
    }

    /// Removes the secrets, then the row, then tells the scheduler. Secrets that cannot be
    /// removed are `.secretRemovalFailed` and leave the config as it was, so that a key is
    /// never left in the store with no config to remove it by. A row that cannot be removed
    /// after its secrets were is `.storage`: the config stays listed without its key, and
    /// removing it again finishes the job.
    public func removeConfig(id: String) async throws(ConfigImportFailure) {
        do throws(SecretStoreError) {
            try environment.secrets.remove(SecretReference(configID: id))
        } catch {
            throw .secretRemovalFailed
        }
        do throws(StorageError) {
            try await database.cloudConfigs.remove(id: id)
        } catch {
            throw .storage(error)
        }
        await pushConfigs()
    }

    /// The retry tap of 听书 and of a config (PLAN 6.7).
    public func retryCloud() async {
        await scheduler.trigger(.retryTap)
    }

    // MARK: - Pushing

    private func editConfig(_ id: String, _ change: (inout StoredCloudConfig) -> Void) async throws(StorageError) {
        guard var config = try await database.cloudConfigs.config(id: id) else { throw .notFound }
        change(&config)
        try await database.cloudConfigs.update(config)
        await pushConfigs()
    }

    /// The speed of the config `id` as stored (requests-6 decision 49): 1× without one, or
    /// for a config that is gone.
    func configSpeed(_ id: String) -> Double {
        PlaybackRate.normalized(storedConfigs.first { $0.id == id }?.speed ?? PlaybackRate.normal)
    }

    /// Reads the list and pushes it.
    func pushConfigs() async {
        guard let list = try? await database.cloudConfigs.all() else { return }
        await push(list)
    }

    /// Hands the list to the scheduler (an empty one without the cloud consent), tagged with
    /// the config revision (design-2 §8.3), unless both are what the scheduler has already.
    /// Each config's speed goes to the coordinator first (requests-6 decision 49), so its
    /// next demand asks the configs at their speeds as the scheduler takes them.
    func push(_ list: [StoredCloudConfig]) async {
        storedConfigs = list
        let configs = Self.schedulerConfigs(list, hasCloudConsent: hasCloudConsent)
        let revision = configRevision
        let scheduler = scheduler
        await pushes.run { [weak self] in
            guard let self else { return }
            await self.pushPreferences()
            guard await self.takeConfigs(configs, revision: revision) else { return }
            await scheduler.setConfigs(configs, revision: revision)
        }
    }

    /// True when `configs` or `revision` differ from those pushed last, which they now are.
    private func takeConfigs(_ configs: [SchedulerConfig], revision: UInt64) -> Bool {
        guard configs != pushedConfigs || revision != pushedRevision else { return false }
        pushedConfigs = configs
        pushedRevision = revision
        return true
    }

    // MARK: - Warming up (design-2 §2.6 F2)

    /// The reader opened `bookID`, or 听书 or the full player shows it: if the next Play
    /// would ask a cloud config for audio, the scheduler runs the keyless check that Play
    /// would owe now (`SchedulerTrigger.prepareToPlay`), so DNS, TCP and TLS are done when
    /// the text request goes. Free: no key, no text, and only with consent and a usable
    /// config. The scheduler itself skips it when the on-device voice was chosen or the
    /// voice in use has the sentence at the listening playhead stored. The check is of the
    /// config's host, not of the book, so a book that is not the one open for listening
    /// (the reader's first open of it) warms the connection as well.
    public func prepareToPlay(bookID: String) async {
        guard hasCloudConsent, !bookID.isEmpty,
              storedConfigs.contains(where: { $0.isEnabled && $0.keyFingerprint != nil && StoredConfigShape($0).azure != nil })
        else { return }
        await scheduler.trigger(.prepareToPlay)
    }
}

/// The stored list and the scheduler's link as `configs()` has received them.
struct ConfigsFold: Sendable {
    var stored: [StoredCloudConfig]?
    var link: LinkStatus?
}

/// One config's secrets while a commit may still have to put them back as they were.
private struct SecretKeeper {
    let store: any SecretStore
    let reference: SecretReference
    /// What was stored before `replace`; nil when nothing was replaced yet.
    private var previous: ConfigSecrets??

    init(store: any SecretStore, reference: SecretReference) {
        self.store = store
        self.reference = reference
    }

    mutating func replace(with secrets: ConfigSecrets) throws(ConfigImportFailure) {
        do throws(SecretStoreError) {
            previous = .some(try store.secrets(for: reference))
            try store.store(secrets, for: reference)
        } catch {
            throw .secretStoreFailed
        }
    }

    /// Puts back what `replace` replaced. A store that fails now keeps the new secrets; the
    /// row that would use them was not written.
    func restore() {
        guard let previous else { return }
        if let previous {
            try? store.store(previous, for: reference)
        } else {
            try? store.remove(reference)
        }
    }
}
