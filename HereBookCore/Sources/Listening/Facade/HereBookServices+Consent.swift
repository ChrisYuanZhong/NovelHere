import Foundation
import ListeningContracts
import ListeningScheduler
import Storage

// The consent before the first cloud request (PLAN 10 first run, 14: App Review 5.1.2(i)),
// enforced here and not in the screens: without it the scheduler holds no cloud config, so
// nothing reaches the cloud (no text, no reachability check, nothing else).
extension HereBookServices {
    /// When the user agreed, nil while they have not: now and after every change.
    public func cloudConsent() -> AsyncStream<Date?> {
        storage.lasting { [settings = database.settings] in settings.observe(PrivacySettings.cloudConsent) }
    }

    /// Records the consent (the first date is kept when it is given again) and hands the
    /// scheduler the stored configs before returning.
    public func giveCloudConsent() async throws(StorageError) {
        if try await database.settings.value(for: PrivacySettings.cloudConsent) == nil {
            try await database.settings.set(environment.dates.now(), for: PrivacySettings.cloudConsent)
        }
        await setCloudConsent(true)
    }

    /// Takes every config from the scheduler, then forgets the consent: no new request goes
    /// out once this returns, even when the write fails (then it throws, and the consent
    /// stays withdrawn in this process). A response already arriving may finish; what it
    /// brings is kept, as it is counted either way.
    public func withdrawCloudConsent() async throws(StorageError) {
        await setCloudConsent(false)
        try await database.settings.set(nil, for: PrivacySettings.cloudConsent)
    }

    /// Pushes the configs again when the consent changed (the two calls above).
    func setCloudConsent(_ given: Bool) async {
        guard given != hasCloudConsent else { return }
        hasCloudConsent = given
        await push(storedConfigs)
    }

    /// What the scheduler is given of the stored configs: all of them with the consent,
    /// none without. The listening speed is not in them: the scheduler takes it from the
    /// coordinator's demand and asks every config at it (design-2 §1.3), so the new
    /// fingerprint and the coordinator's anchor arrive in one message.
    static func schedulerConfigs(_ stored: [StoredCloudConfig], hasCloudConsent: Bool) -> [SchedulerConfig] {
        guard hasCloudConsent else { return [] }
        return stored.map(SchedulerConfig.init)
    }
}
