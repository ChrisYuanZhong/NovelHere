import CoreModel
import Foundation
import TTSConfig
import TTSControl
import TTSPlanning

/// One cloud config as the scheduler takes it: everything about it that decides what may be
/// sent, without its secret. The facade builds these from `Storage.StoredCloudConfig` rows
/// (re-classifying `storedJSON` with `TTSConfigImporter.classify`) and hands the whole list,
/// in the user's order, to `SynthesisScheduler.setConfigs` after every change.
public struct SchedulerConfig: Sendable, Equatable, Identifiable {
    /// `ImportedCloudConfig.id`; also the `SecretReference.configID` of its key.
    public var id: String
    /// The native Azure provider's view of the config; nil for a config of a shape v1
    /// cannot use. Such a config is listed (`LinkState.unusable`) and never offered to the
    /// gate.
    public var azure: AzureVoiceConfig?
    public var isEnabled: Bool
    public var tier: ConfigTier
    /// `StoredCloudConfig.hasSucceededBefore` (decides `configError` vs network trouble).
    public var hasSucceededBefore: Bool
    /// "每次请求字数" (PLAN 6.2): the user's value, else the config's `maxWordCount`
    /// (`AzureVoiceConfig.maxRequestCharacters`), clamped to `RequestSize.range`.
    public var requestSize: Int
    /// PLAN 5.3's editable limit; the limiter of the config's key keeps 2 of them free.
    public var requestsPerMinute: Int
    /// `ConfigSecrets.keyFingerprint` of the stored key: what usage and the rate limit are
    /// kept by. Nil when no key is stored (`LinkState.missingKey`, never offered to the gate).
    public var keyFingerprint: String?
    /// Day of the month (UTC) the usage period starts on; nil = the ledger's default. For
    /// configs sharing a key, the first of them in the user's order that sets one decides.
    public var usageResetDay: Int?

    public init(
        id: String, azure: AzureVoiceConfig?, isEnabled: Bool = true, tier: ConfigTier = .unknown,
        hasSucceededBefore: Bool = false, requestSize: Int? = nil,
        requestsPerMinute: Int = ProviderLimitDefaults.requestsPerMinute, keyFingerprint: String?,
        usageResetDay: Int? = nil
    ) {
        self.id = id
        self.azure = azure
        self.isEnabled = isEnabled
        self.tier = tier
        self.hasSucceededBefore = hasSucceededBefore
        self.requestSize = RequestSize.clamped(
            requestSize ?? azure?.maxRequestCharacters ?? RequestSize.defaultCharacters)
        self.requestsPerMinute = max(1, requestsPerMinute)
        self.keyFingerprint = keyFingerprint
        self.usageResetDay = usageResetDay
    }
}

/// The settings of PLAN 6 the scheduler plans with. The facade reads them from
/// `Storage.ListeningSettings` and hands them over at launch and after every change.
public struct SchedulerSettings: Sendable, Equatable {
    /// "向前缓冲", "向后保留", the size cap, the resume reserve (PLAN 6.3).
    public var buffer: BufferSettings
    /// "Downloads default to Wi-Fi only" (PLAN 6.3): buffering-purpose requests carry a
    /// `NetworkAllowance` without cellular and expensive networks.
    public var downloadsOnWiFiOnly: Bool

    public init(buffer: BufferSettings = BufferSettings(), downloadsOnWiFiOnly: Bool = true) {
        self.buffer = buffer
        self.downloadsOnWiFiOnly = downloadsOnWiFiOnly
    }
}

/// Records a config's first success (PLAN 6.7: `configError` is only for a config that has
/// never succeeded). Implemented in the facade over `CloudConfigRepository.markSucceeded`;
/// called by the scheduler once per config, after its first complete audible response.
public protocol ConfigSuccessRecording: Sendable {
    func markSucceeded(configID: String) async
}

/// What `SynthesisScheduler.salvageLeftovers` did with the leftovers of a killed process.
public struct LeftoverSalvageReport: Sendable, Equatable {
    /// Ended with `fail(keeping:)` and something kept.
    public var kept: Int
    /// Ended with nothing kept (no confirmed sentence end, or the chapter text changed).
    public var discarded: Int
    /// Could not be ended now (the store refused); handed back again by the next
    /// reconciliation.
    public var unsettled: Int

    public init(kept: Int = 0, discarded: Int = 0, unsettled: Int = 0) {
        self.kept = kept
        self.discarded = discarded
        self.unsettled = unsettled
    }
}
