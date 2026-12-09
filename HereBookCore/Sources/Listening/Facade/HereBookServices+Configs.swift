import CoreModel
import Foundation
import ListeningContracts
import ListeningScheduler
import ListeningShared
import Storage
import TTSConfig
import TTSControl

// Cloud configs (PLAN 5): edits, the list with its state, and the push to the scheduler
// after every change. Add Voice and the voice editor are `HereBookServices+AzureSetup`.
extension HereBookServices {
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
            output: { fold in
                fold.stored.map { list in
                    list.map { stored in
                        // The key's day, as the meters count it (`UsageKey.resetDay`).
                        let day = stored.keyFingerprint.map { UsageKey.resetDay(of: $0, in: list) } ?? 1
                        return ConfigSummary(stored, link: fold.link, usageResetDay: day)
                    }
                }
            })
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
        try await editConfig(id) { row in
            let range = StoredConfigShape(row).voice?.requestSizeRange ?? RequestSize.range
            row.requestSize = size.map { RequestSize.clamped($0, to: range) }
        }
    }

    /// "First Request" (首次请求, design-2 §2.1) for one config, clamped to
    /// `FirstRequestSize.range`; nil returns to `FirstRequestSize.defaultCharacters`. In use
    /// it is never more than the later size (`ConfigSummary.effectiveRequestSize`). Tests
    /// set it so; the editor saves it with its draft.
    func setConfigFirstRequestSize(_ size: Int?, id: String) async throws(StorageError) {
        try await editConfig(id) { $0.firstRequestSize = size.map(FirstRequestSize.clamped) }
    }

    /// "校准用量" (owner question 24): the usage this month of the key `configID` uses set
    /// to `used`, the figure the provider shows (the key may also be used elsewhere). Every
    /// voice on the key shows it. False when there is no such voice or it has no key.
    @discardableResult
    public func calibrateUsage(configID: String, used: Int) async -> Bool {
        guard let stored = storedConfigs.first(where: { $0.id == configID }), let fingerprint = stored.keyFingerprint
        else { return false }
        let terms = KeyTerms(
            requestsPerMinute: stored.requestsPerMinute ?? ProviderLimitDefaults.requestsPerMinute,
            resetDay: UsageKey.resetDay(of: fingerprint, in: storedConfigs),
            maxRequestsAtOnce: StoredConfigShape(stored).voice?.maxRequestsAtOnce)
        await scheduler.calibrateUsage(keyFingerprint: fingerprint, used: max(used, 0), terms: terms)
        return true
    }

    /// The day the usage month starts (owner question 24), written on every config of
    /// `keyFingerprint` after an editor's row: the usage is the key's.
    func writeUsageResetDay(_ day: Int?, keyFingerprint: String?) async throws(StorageError) {
        guard let day, let keyFingerprint else { return }
        try await database.cloudConfigs.setUsageResetDay(Self.clampedResetDay(day), keyFingerprint: keyFingerprint)
    }

    static func clampedResetDay(_ day: Int) -> Int {
        min(max(day, UsagePeriod.resetDayRange.lowerBound), UsagePeriod.resetDayRange.upperBound)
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
    public func removeConfig(id: String) async throws(ConfigRemovalFailure) {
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
        let changed = list != storedConfigs
        storedConfigs = list
        // The records compare each download with the voices and speeds (decision 51).
        if changed { await downloadRunner.refreshRecords() }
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
              storedConfigs.contains(where: { $0.isEnabled && $0.keyFingerprint != nil && StoredConfigShape($0).voice != nil })
        else { return }
        await scheduler.trigger(.prepareToPlay)
    }
}

/// The stored list and the scheduler's link as `configs()` has received them.
struct ConfigsFold: Sendable {
    var stored: [StoredCloudConfig]?
    var link: LinkStatus?
}
