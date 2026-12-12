import CoreModel
import Foundation
import Synchronization
import TTSConfig
import TTSControl
import TTSPlanning

/// One cloud config as the scheduler takes it: everything about it that decides what may be
/// sent, without its secret. The facade builds these from `Storage.StoredCloudConfig` rows
/// (reading `storedJSON` again with `StoredConfigReader.classify`) and hands the whole list,
/// in the user's order, to `SynthesisScheduler.setConfigs` after every change.
public struct SchedulerConfig: Sendable, Equatable, Identifiable {
    /// `StoredCloudConfig.id`; also the `SecretReference.configID` of its key.
    public var id: String
    /// The provider's view of the config (Azure, or an OpenAI-compatible server, decision
    /// 96); nil for a config of a shape this build cannot use. Such a config is listed
    /// (`LinkState.unusable`) and never offered to the gate.
    public var voice: CloudVoiceConfig?

    /// The Azure settings of an Azure voice.
    public var azure: AzureVoiceConfig? {
        get { voice?.azure }
        set { voice = newValue.map(CloudVoiceConfig.azure) }
    }
    public var isEnabled: Bool
    public var tier: ConfigTier
    /// `StoredCloudConfig.hasSucceededBefore` (decides `configError` vs network trouble).
    public var hasSucceededBefore: Bool
    /// "每次请求字数" (PLAN 6.2), the later requests of design-2 §2.1: the user's value, else
    /// the config's `maxWordCount` (`CloudVoiceConfig.maxRequestCharacters`), clamped to
    /// the provider's `CloudVoiceConfig.requestSizeRange`.
    public var requestSize: Int
    /// "首次请求" (design-2 §2.1): the first request after Play, a seek or a retune,
    /// clamped to `FirstRequestSize.range`; 100 for a config that never set one. In use it
    /// never exceeds `requestSize` (`AheadPlanner.Ladder.steps`).
    public var firstRequestSize: Int
    /// PLAN 5.3's editable limit; the limiter of the config's key keeps 2 of them free.
    public var requestsPerMinute: Int
    /// `ConfigSecrets.keyFingerprint` of the stored key: what usage and the rate limit are
    /// kept by. Nil when no key is stored (`LinkState.missingKey`, never offered to the gate).
    public var keyFingerprint: String?
    /// Day of the month (UTC) the usage period starts on; nil = the ledger's default. For
    /// configs sharing a key, the first of them in the user's order that sets one decides.
    public var usageResetDay: Int?
    /// `StoredCloudConfig.name`: what the Short-term Buffer calls audio of this config's
    /// voice, as a download calls its own (`SourcedCoverage.voiceName`). Empty: the voice id.
    public var name: String

    public init(
        id: String, voice: CloudVoiceConfig?, isEnabled: Bool = true, tier: ConfigTier = .unknown,
        hasSucceededBefore: Bool = false, requestSize: Int? = nil,
        requestsPerMinute: Int = ProviderLimitDefaults.requestsPerMinute, keyFingerprint: String?,
        usageResetDay: Int? = nil, firstRequestSize: Int? = nil, name: String = ""
    ) {
        self.id = id
        self.name = name
        self.voice = voice
        self.isEnabled = isEnabled
        self.tier = tier
        self.hasSucceededBefore = hasSucceededBefore
        self.requestSize = RequestSize.clamped(
            requestSize ?? voice?.maxRequestCharacters ?? RequestSize.defaultCharacters,
            to: voice?.requestSizeRange ?? RequestSize.range)
        self.firstRequestSize = FirstRequestSize.clamped(firstRequestSize ?? FirstRequestSize.defaultCharacters)
        self.requestsPerMinute = max(1, requestsPerMinute)
        self.keyFingerprint = keyFingerprint
        self.usageResetDay = usageResetDay
    }

    /// An Azure voice's config.
    public init(
        id: String, azure: AzureVoiceConfig?, isEnabled: Bool = true, tier: ConfigTier = .unknown,
        hasSucceededBefore: Bool = false, requestSize: Int? = nil,
        requestsPerMinute: Int = ProviderLimitDefaults.requestsPerMinute, keyFingerprint: String?,
        usageResetDay: Int? = nil, firstRequestSize: Int? = nil
    ) {
        self.init(
            id: id, voice: azure.map(CloudVoiceConfig.azure), isEnabled: isEnabled, tier: tier,
            hasSucceededBefore: hasSucceededBefore, requestSize: requestSize, requestsPerMinute: requestsPerMinute,
            keyFingerprint: keyFingerprint, usageResetDay: usageResetDay, firstRequestSize: firstRequestSize)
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
    /// Play First (requests-6 decision 51; `listening.playFirstOrder`). The text a source
    /// ranked above Current covers is left unbought by playback's planner: that source
    /// plays there, online too (`ChapterView.excluded(forVoiceAt:)`).
    public var playFirstOrder: PlayFirstOrder
    #if DEBUG
    /// `-NHRequestSizeOverride n` (design-2 §2.5): every config's later requests are at
    /// most n characters (the first size is never above the later one). From
    /// `SchedulerConfig.requestSizeOverride` unless given.
    public var requestSizeOverride: Int?
    /// `-NHAheadTargetOverride s`: the ahead buffer is s seconds of listening instead of
    /// the "向前缓冲" minutes. From `SchedulerConfig.aheadTargetOverride` unless given.
    public var aheadTargetOverrideSeconds: TimeInterval?
    /// `-NHInjectDownloadFault 429:<n>`: the scheduler's next n download requests settle as
    /// a synthetic 429 without reaching the provider. Taken once per scheduler, the first
    /// time settings carry a new count. From `SchedulerConfig.injectedDownloadFaults`
    /// unless given.
    public var injectedDownloadFaults: Int
    #endif

    public init(
        buffer: BufferSettings = BufferSettings(), downloadsOnWiFiOnly: Bool = false,
        playFirstOrder: PlayFirstOrder = .default
    ) {
        self.buffer = buffer
        self.downloadsOnWiFiOnly = downloadsOnWiFiOnly
        self.playFirstOrder = playFirstOrder
        #if DEBUG
        requestSizeOverride = SchedulerConfig.requestSizeOverride
        aheadTargetOverrideSeconds = SchedulerConfig.aheadTargetOverride
        injectedDownloadFaults = SchedulerConfig.injectedDownloadFaults
        #endif
    }
}

extension SchedulerSettings {
    /// What a scheduler holds before the facade's first `setSettings`: the defaults, with no
    /// injected download fault taken yet (the first push carries them).
    static var beforeFirstPush: SchedulerSettings {
        var settings = SchedulerSettings()
        #if DEBUG
        settings.injectedDownloadFaults = 0
        #endif
        return settings
    }
}

#if DEBUG
/// The DEBUG overrides of the live Azure runs (design-2 §2.5, build plan §10), compiled
/// only in DEBUG. The app's harness (`AppModel+DebugListening`, simulator only) sets them
/// from `-NHRequestSizeOverride` and `-NHAheadTargetOverride` before the services launch;
/// every `SchedulerSettings` made afterward carries them to the scheduler.
extension SchedulerConfig {
    private struct DebugOverrides {
        var requestSize: Int?
        var aheadTarget: TimeInterval?
        var downloadFaults = 0
    }

    private static let debugOverrides = Mutex(DebugOverrides())

    /// Later requests are at most this many characters (clamped to `RequestSize.range`);
    /// nil: no override.
    public static var requestSizeOverride: Int? {
        get { debugOverrides.withLock { $0.requestSize } }
        set { debugOverrides.withLock { $0.requestSize = newValue.map(RequestSize.clamped) } }
    }

    /// The ahead buffer in seconds of listening; nil: the "向前缓冲" setting.
    public static var aheadTargetOverride: TimeInterval? {
        get { debugOverrides.withLock { $0.aheadTarget } }
        set { debugOverrides.withLock { $0.aheadTarget = newValue.map { $0.isFinite ? max($0, 0) : 0 } } }
    }

    /// `-NHInjectDownloadFault 429:<n>` (design-3 §9, device check D10): the next n
    /// download requests settle as a synthetic 429 (no `Retry-After`) without reaching the
    /// provider, so nothing is sent. Each one counts as a real 429 for the gate and the
    /// limiter (`rateLimited`, the cooldown, the busy failover). Carried by every
    /// `SchedulerSettings` made afterward (`injectedDownloadFaults`).
    public static var injectedDownloadFaults: Int {
        get { debugOverrides.withLock { $0.downloadFaults } }
        set { debugOverrides.withLock { $0.downloadFaults = max(newValue, 0) } }
    }
}
#endif

/// Records a config's first success (PLAN 6.7: `configError` is only for a config that has
/// never succeeded). Implemented in the facade over `CloudConfigRepository.markSucceeded`;
/// called by the scheduler once per config, after its first complete audible response.
public protocol ConfigSuccessRecording: Sendable {
    func markSucceeded(configID: String) async
}

/// What `SynthesisScheduler.discardLeftovers` did with the leftovers of a killed process.
public struct LeftoverReport: Sendable, Equatable {
    /// Ended with nothing kept.
    public var discarded: Int
    /// Could not be ended now (the store refused): held as any sink the store refused
    /// to end, its range on its way for the planners and the store held, until the store
    /// check ends it (`SynthesisScheduler.checkHeldStore`); the next reconciliation also
    /// hands it back.
    public var unsettled: Int

    public init(discarded: Int = 0, unsettled: Int = 0) {
        self.discarded = discarded
        self.unsettled = unsettled
    }
}
