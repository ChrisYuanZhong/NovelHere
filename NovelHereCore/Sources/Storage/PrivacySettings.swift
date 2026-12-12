import Foundation

/// Settings about what may leave the device, as keys for `SettingsRepository`.
public enum PrivacySettings {
    /// When the user agreed that book text is sent to their cloud voice service (PLAN 10
    /// first run, 14: App Review 5.1.2(i), consent before the first cloud request); nil while
    /// they have not, or after they withdrew. Written only by `NovelHereServices`
    /// (`giveCloudConsent`, `withdrawCloudConsent`), which hands the scheduler no cloud
    /// config while it is nil.
    public static let cloudConsent = SettingKey<Date?>("privacy.cloudConsent", default: nil)
}
