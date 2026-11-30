import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import TTSConfig
import TTSControl
import TTSPlanning

/// Why `HereBookServices.launch` failed. The app shows it and offers nothing that would
/// start over with an empty database: `AudioStore.reconcile()` against an empty index
/// would delete every audio file as an orphan, all of it counted against the user's quota.
public enum LaunchError: Error, Equatable, Sendable {
    /// The database could not be opened or migrated (`.newerSchema`: written by a later
    /// version of the app).
    case database(StorageError)
    /// The audio index and the files could not be reconciled.
    case audioStore(AudioStoreError)
    /// A directory under Application Support could not be made (Cocoa error code).
    case fileSystem(code: Int)
}

/// One config of an imported file, as the confirmation screen shows it (PLAN 5.1: the
/// destination host and voice, and a confirmation). Holds no secret.
public struct ConfigImportCandidate: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var group: String?
    /// The host the key will be sent to.
    public var destinationHost: String?
    public var voice: String?
    /// Why v1 cannot use it (it is saved anyway, marked "暂不支持", PLAN 5.2).
    public var unsupportedReason: UnsupportedReason?
    /// A config with this id is in the list already: committing replaces it (an edit).
    public var replacesExisting: Bool
    /// The file carried a key for it.
    public var hasKey: Bool

    public init(
        id: String, name: String, group: String?, destinationHost: String?, voice: String?,
        unsupportedReason: UnsupportedReason?, replacesExisting: Bool, hasKey: Bool
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.destinationHost = destinationHost
        self.voice = voice
        self.unsupportedReason = unsupportedReason
        self.replacesExisting = replacesExisting
        self.hasKey = hasKey
    }
}

/// A parsed config file waiting for the user's confirmation. The secrets it carries stay
/// inside (`ImportedCloudConfig` prints them redacted) until `commitConfigImport` moves them
/// to the `SecretStore`.
public struct ConfigImportPreview: Sendable {
    public let candidates: [ConfigImportCandidate]
    let configs: [ImportedCloudConfig]

    init(candidates: [ConfigImportCandidate], configs: [ImportedCloudConfig]) {
        self.candidates = candidates
        self.configs = configs
    }
}

/// Why a config import or edit failed. Typed; the app localises.
public enum ConfigImportFailure: Error, Equatable, Sendable {
    /// `TTSConfigImportError`.
    case invalidJSON
    case notObjectOrArray
    case noConfigs
    /// The picked file could not be read.
    case unreadableFile
    /// The secret store refused to store (`SecretStoreError`): nothing of that config was
    /// saved.
    case secretStoreFailed
    /// The secret store refused to remove a config's secrets (`removeConfig`): the config
    /// and its key are kept.
    case secretRemovalFailed
    /// Storage still finds something secret-looking in the config (`StorageError
    /// .unredactedSecret`). The app tells the user and may commit again with
    /// `removingSuspectedSecrets`, which drops those values for good.
    case suspectedSecret(configID: String)
    case storage(StorageError)
}

/// One config as the settings list shows it (PLAN 5.4: ordered, each can be tested,
/// reordered, disabled).
public struct ConfigSummary: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var host: String?
    public var voice: String?
    public var isEnabled: Bool
    public var tier: ConfigTier
    /// The effective "每次请求字数".
    public var requestSize: Int
    /// What `requestSize` is without the user's own value (`setConfigRequestSize(nil, ...)`):
    /// the config's `maxWordCount`, else `RequestSize.defaultCharacters`, clamped.
    public var defaultRequestSize: Int
    /// Nil for a config v1 can use.
    public var unsupportedReason: UnsupportedReason?
    public var hasKey: Bool
    /// The scheduler's view of it; nil before the scheduler has seen the config.
    public var link: ConfigLinkStatus?

    public init(
        id: String, name: String, host: String?, voice: String?, isEnabled: Bool, tier: ConfigTier, requestSize: Int,
        defaultRequestSize: Int, unsupportedReason: UnsupportedReason?, hasKey: Bool, link: ConfigLinkStatus?
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.voice = voice
        self.isEnabled = isEnabled
        self.tier = tier
        self.requestSize = requestSize
        self.defaultRequestSize = defaultRequestSize
        self.unsupportedReason = unsupportedReason
        self.hasKey = hasKey
        self.link = link
    }
}

/// The usage meter of one subscription key (PLAN 6.6: 已用 / 约剩余小时数, and the losses
/// shown as "已发送未收到音频"). Information only; nothing is blocked by it.
public struct UsageMeter: Sendable, Equatable, Identifiable {
    /// `ConfigSecrets.keyFingerprint` of the key (not secret).
    public var id: String
    /// The configs that use the key, in the user's order.
    public var configIDs: [String]
    public var period: UsagePeriod
    public var totals: UsageTotals
    /// The editable allowance of the first of those configs (PLAN 5.3, default 500,000).
    public var monthlyAllowance: Int
    /// Listening hours the rest of the allowance buys at the voice's measured characters
    /// per second; nil when nothing has been measured.
    public var hoursLeft: Double?

    public init(
        id: String, configIDs: [String], period: UsagePeriod, totals: UsageTotals, monthlyAllowance: Int,
        hoursLeft: Double?
    ) {
        self.id = id
        self.configIDs = configIDs
        self.period = period
        self.totals = totals
        self.monthlyAllowance = monthlyAllowance
        self.hoursLeft = hoursLeft
    }
}

/// Every listening setting of `Storage.ListeningSettings`, as one value for the settings
/// screens.
public struct ListeningSettingsValues: Sendable, Equatable {
    public var buffer: BufferSettings
    public var localVoiceGrace: LocalVoiceGrace
    public var playbackRate: Double
    public var localVoiceID: String?
    public var downloadsOnWiFiOnly: Bool
    public var speaksChapterTitles: Bool
    public var skipsFrontMatter: Bool
    public var usageReminderPercent: Int?
    /// 跳转步长 (PLAN 8).
    public var steps: StepSettings

    public init(
        buffer: BufferSettings = ListeningSettings.buffer.defaultValue,
        localVoiceGrace: LocalVoiceGrace = ListeningSettings.localVoiceGrace.defaultValue,
        playbackRate: Double = ListeningSettings.playbackRate.defaultValue,
        localVoiceID: String? = ListeningSettings.localVoiceID.defaultValue,
        downloadsOnWiFiOnly: Bool = ListeningSettings.downloadsOnWiFiOnly.defaultValue,
        speaksChapterTitles: Bool = ListeningSettings.speaksChapterTitles.defaultValue,
        skipsFrontMatter: Bool = ListeningSettings.skipsFrontMatter.defaultValue,
        usageReminderPercent: Int? = ListeningSettings.usageReminderPercent.defaultValue,
        steps: StepSettings = ListeningSettings.steps.defaultValue
    ) {
        self.buffer = buffer
        self.localVoiceGrace = localVoiceGrace
        self.playbackRate = playbackRate
        self.localVoiceID = localVoiceID
        self.downloadsOnWiFiOnly = downloadsOnWiFiOnly
        self.speaksChapterTitles = speaksChapterTitles
        self.skipsFrontMatter = skipsFrontMatter
        self.usageReminderPercent = usageReminderPercent
        self.steps = steps
    }
}

/// One edit of the replacement rules (PLAN 6.10), as the rules screen makes it.
public enum RuleChange: Sendable, Equatable {
    /// Adds the rule at the end of the list, or puts it in place of the rule with its id.
    case save(ReplacementRule)
    case remove(id: UUID)

    /// The list after the change, as `ReplacementRuleRepository` will hold it.
    func applied(to rules: [ReplacementRule]) -> [ReplacementRule] {
        switch self {
        case .save(let rule):
            guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return rules + [rule] }
            var changed = rules
            changed[index] = rule
            return changed
        case .remove(let id):
            return rules.filter { $0.id != id }
        }
    }
}

/// Why a rule change could not be previewed or saved. Typed; the app localises.
public enum RuleChangeFailure: Error, Equatable, Sendable {
    /// `ReplacementRule.validate()`: the pipeline would ignore the rule.
    case invalidRule(ReplacementRule.ValidationError)
    /// The rules could not be read or the change not saved (`.unknownBook`: the rule names
    /// a book that is not in the library).
    case storage(StorageError)
    /// What is stored could not be read, or the invalidated audio not removed.
    case audioStore(AudioStoreError)
}

extension StoredAudioAmount {
    /// Adds what another chapter or voice would invalidate.
    mutating func add(_ other: StoredAudioAmount) {
        pieceIDs += other.pieceIDs
        byteCount += other.byteCount
        seconds += other.seconds
    }
}
