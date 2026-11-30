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
    /// none without.
    /// Each config carries the listening speed as its server rate (SSML prosody rate, in the
    /// fingerprint too), so audio at another speed is not played at this one.
    static func schedulerConfigs(_ stored: [StoredCloudConfig], hasCloudConsent: Bool, speed: Double) -> [SchedulerConfig] {
        guard hasCloudConsent else { return [] }
        let rate = serverRate(speed: speed)
        return stored.map { row in
            var config = SchedulerConfig(row)
            if let rate, var azure = config.azure {
                azure.serverRate = rate
                config.azure = azure
            }
            return config
        }
    }

    /// The prosody rate for `speed`: a multiplier with two decimals ("1.25"), nil at 1x
    /// (no markup, which Azure bills).
    static func serverRate(speed: Double) -> String? {
        let clamped = PlaybackRate.clamped(speed)
        guard abs(clamped - PlaybackRate.normal) > 0.001 else { return nil }
        return String(format: "%.2f", clamped)
    }
}
