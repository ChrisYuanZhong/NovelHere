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

/// Why a config import or edit failed. Typed; the app localizes.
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
    /// The effective "Later Requests" (后续请求, design-2 §2.1; build 1's "每次请求字数"):
    /// the user's value, else the config's `maxWordCount`, else `RequestSize.defaultCharacters`,
    /// clamped to `RequestSize.range`.
    public var requestSize: Int
    /// What `requestSize` is without the user's own value (`setConfigRequestSize(nil, ...)`):
    /// the config's `maxWordCount`, else `RequestSize.defaultCharacters`, clamped.
    public var defaultRequestSize: Int
    /// Where `requestSize` comes from: the editor shows "700, from the imported file." with
    /// a "Use 1,000" button for `.importedFile` (design-2 §2.1).
    public var requestSizeSource: RequestSizeSource
    /// "First Request" (首次请求) as set: the user's value, else
    /// `FirstRequestSize.defaultCharacters`, clamped to `FirstRequestSize.range`. The
    /// editor's stepper shows it, with `requestSize` as its upper bound.
    public var firstRequestSize: Int
    /// The size the first request really has: `min(firstRequestSize, requestSize)`
    /// (design-2 §2.1, "first never exceeds later").
    public var effectiveRequestSize: Int
    /// Nil for a config v1 can use.
    public var unsupportedReason: UnsupportedReason?
    public var hasKey: Bool
    /// The first four hex digits of the stored key's fingerprint, uppercased ("3F9A"): a
    /// non-secret ID that tells two keys apart (design-2 §8.1, "Saved · ID 3F9A"). The key
    /// itself is never read for it. Nil without a key.
    public var keyID: String?
    /// The config's Azure settings (voice, options, region, voice choices), for the voice
    /// editor; nil for a config v1 cannot use. Holds no key.
    public var azure: AzureVoiceConfig?
    /// The voice's own speed (requests-6 decision 49), `PlaybackRate.range`: 1× when none
    /// was set. Shown and edited in the voice editor; the player sets it while this voice
    /// is current.
    public var speed: Double
    /// The scheduler's view of it; nil before the scheduler has seen the config.
    public var link: ConfigLinkStatus?

    public init(
        id: String, name: String, host: String?, voice: String?, isEnabled: Bool, tier: ConfigTier, requestSize: Int,
        defaultRequestSize: Int, requestSizeSource: RequestSizeSource = .default,
        firstRequestSize: Int = FirstRequestSize.defaultCharacters, unsupportedReason: UnsupportedReason?,
        hasKey: Bool, keyID: String? = nil, azure: AzureVoiceConfig? = nil, speed: Double = PlaybackRate.normal,
        link: ConfigLinkStatus?
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.voice = voice
        self.isEnabled = isEnabled
        self.tier = tier
        self.requestSize = requestSize
        self.defaultRequestSize = defaultRequestSize
        self.requestSizeSource = requestSizeSource
        self.firstRequestSize = firstRequestSize
        effectiveRequestSize = min(firstRequestSize, requestSize)
        self.unsupportedReason = unsupportedReason
        self.hasKey = hasKey
        self.keyID = keyID
        self.azure = azure
        self.speed = PlaybackRate.normalized(speed)
        self.link = link
    }

    /// The non-secret key ID of a key fingerprint (`keyID`).
    public static func keyID(ofFingerprint fingerprint: String?) -> String? {
        guard let fingerprint, fingerprint.count >= 4 else { return nil }
        return String(fingerprint.prefix(4)).uppercased()
    }
}

/// Where a config's later request size comes from (design-2 §2.1).
public enum RequestSizeSource: Sendable, Equatable {
    /// The user set it (`setConfigRequestSize`).
    case user
    /// The imported file's `maxWordCount` (the owner's build-1 voice says 700).
    case importedFile
    /// Neither: `RequestSize.defaultCharacters`.
    case `default`
}

/// Why adding or editing a voice failed (design-2 §7.7, §8.2). Typed; the app localizes.
public enum ConfigSaveFailure: Error, Equatable, Sendable {
    /// No config has this id.
    case notFound
    /// The config is not an Azure config v1 can use: it has no editor.
    case notAzure
    /// The name is empty after trimming.
    case emptyName
    /// The key is empty or has characters a request header can't carry.
    case invalidKey
    /// The pitch is outside −50%…+50% or not a percentage (`AzureVoiceEdit.pitch`).
    case invalidPitch
    /// The voice is not in the region's cached voice list.
    case voiceNotListed
    /// The key could not be stored (`SecretStoreError`); nothing was saved.
    case secretStoreFailed
    /// The JSON the setup wrote was refused by the importer or by Storage's redaction
    /// check: an app bug, shown with the storage message.
    case rejectedJSON
    case storage(StorageError)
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

/// Every listening setting of `Storage.ListeningSettings` that something reads, as one
/// value for the settings screens (`ListeningSettingsValues.fields` maps each to its row).
/// The usage reminder's (`usageReminderPercent`) is left out until the reminder is built
/// (PLAN 6.6).
public struct ListeningSettingsValues: Sendable, Equatable {
    public var buffer: BufferSettings
    /// When the Buffer Runs Out / 缓冲用尽时: a wait for the cloud voice while playing on.
    public var localVoiceGrace: LocalVoiceGrace
    /// When You Play or Jump / 播放或跳转时 (decision 84): the wait after a command of the
    /// listener (a Play, a move of the playhead, a change of speed or voice).
    public var playStartGrace: LocalVoiceGrace
    /// The on-device voice's own speed (requests-6 decision 49). Each cloud voice's speed is
    /// in its config (`ConfigSummary.speed`).
    public var onDeviceSpeed: Double
    public var localVoiceID: String?
    public var downloadsOnWiFiOnly: Bool
    public var speaksChapterTitles: Bool
    public var skipsFrontMatter: Bool
    /// 跳转步长 (PLAN 8).
    public var steps: StepSettings
    /// Play First / 优先播放 (requests-6 decision 51): the order of Current, Short-term Buffer
    /// and Downloads.
    public var playFirstOrder: PlayFirstOrder
    /// Download Notifications / 离线下载通知 (design-3 §5.7, default on).
    public var downloadNotifications: Bool
    /// Resume After Short Interruptions (requests-8 decision 60, default off).
    public var resumesAfterBriefInterruptions: Bool
    /// Button Style (requests-10 decision 66, arrows by default): read by the full player
    /// only.
    public var stepButtonStyle: StepButtonStyle
    /// Show Sentence as Lyrics (decision 75, default on): read by the full player and, as
    /// `ListeningPreferences.showsSentenceLyrics`, by Now Playing.
    public var showsSentenceLyrics: Bool
    /// Line Length (decision 75): read by the coordinator as
    /// `ListeningPreferences.lyricLineWidth`.
    public var lyricLineWidth: Int

    public init(
        buffer: BufferSettings = ListeningSettings.buffer.defaultValue,
        localVoiceGrace: LocalVoiceGrace = ListeningSettings.localVoiceGrace.defaultValue,
        playStartGrace: LocalVoiceGrace = ListeningSettings.playStartGrace.defaultValue,
        onDeviceSpeed: Double = ListeningSettings.onDeviceSpeed.defaultValue,
        localVoiceID: String? = ListeningSettings.localVoiceID.defaultValue,
        downloadsOnWiFiOnly: Bool = ListeningSettings.downloadsOnWiFiOnly.defaultValue,
        speaksChapterTitles: Bool = ListeningSettings.speaksChapterTitles.defaultValue,
        skipsFrontMatter: Bool = ListeningSettings.skipsFrontMatter.defaultValue,
        steps: StepSettings = ListeningSettings.steps.defaultValue,
        playFirstOrder: PlayFirstOrder = ListeningSettings.playFirstOrder.defaultValue,
        downloadNotifications: Bool = ListeningSettings.downloadNotifications.defaultValue,
        resumesAfterBriefInterruptions: Bool = ListeningSettings.resumesAfterBriefInterruptions.defaultValue,
        stepButtonStyle: StepButtonStyle = ListeningSettings.stepButtonStyle.defaultValue,
        showsSentenceLyrics: Bool = ListeningSettings.showsSentenceLyrics.defaultValue,
        lyricLineWidth: Int = ListeningSettings.lyricLineWidth.defaultValue
    ) {
        self.buffer = buffer
        self.localVoiceGrace = localVoiceGrace
        self.playStartGrace = playStartGrace
        self.onDeviceSpeed = onDeviceSpeed
        self.localVoiceID = localVoiceID
        self.downloadsOnWiFiOnly = downloadsOnWiFiOnly
        self.speaksChapterTitles = speaksChapterTitles
        self.skipsFrontMatter = skipsFrontMatter
        self.steps = steps
        self.playFirstOrder = playFirstOrder
        self.downloadNotifications = downloadNotifications
        self.resumesAfterBriefInterruptions = resumesAfterBriefInterruptions
        self.stepButtonStyle = stepButtonStyle
        self.showsSentenceLyrics = showsSentenceLyrics
        self.lyricLineWidth = lyricLineWidth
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

/// Why a rule change could not be previewed or saved. Typed; the app localizes.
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
