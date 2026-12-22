import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import TTSConfig
import TTSControl
import TTSPlanning

/// Why `NovelHereServices.launch` failed. The app shows it and offers nothing that would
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

/// Why removing a voice failed (`removeConfig`). Typed; the app localizes.
public enum ConfigRemovalFailure: Error, Equatable, Sendable {
    /// The secret store refused to remove the config's key: the config and its key are
    /// kept.
    case secretRemovalFailed
    /// The key was removed but the row was not: the config stays listed without its key,
    /// and removing it again finishes the job.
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
    /// editor; nil for a config of another provider or one this build cannot use. Holds no
    /// key.
    public var azure: AzureVoiceConfig?
    /// The settings of an OpenAI-compatible server's voice (decision 96), for its editor;
    /// nil for any other config. Holds no key.
    public var openAICompatible: OpenAICompatibleVoiceConfig?
    /// The voice's requests carry a key (every Azure voice; an OpenAI-compatible one whose
    /// server wants one). False: `hasKey` names the server's keyless identity, not a key.
    public var usesKey: Bool = true
    /// The requests a minute the voice's limiter allows (`ProviderLimitDefaults`, 20 when
    /// none was set), of which it keeps 2 unused.
    public var requestsPerMinute: Int = ProviderLimitDefaults.requestsPerMinute
    /// The monthly allowance the meters show; nil when the voice has none (a server without
    /// a monthly quota: its row's tier is S0).
    public var monthlyAllowance: Int? = ProviderLimitDefaults.monthlyAllowance
    /// The day of the month (1...28, UTC) the usage month of the voice's key starts: that of
    /// the first of the key's configs that sets one, else 1 (owner question 24). The
    /// editors' Advanced page shows and changes it.
    public var usageResetDay: Int = 1

    /// The voice is one the editor can show: Azure or OpenAI-compatible.
    public var isEditable: Bool { unsupportedReason == nil && (azure != nil || openAICompatible != nil) }
    /// The voice's own speed (requests-6 decision 49), within the voice's own range
    /// (`VoiceSpeeds.range(of:)`: 0.5–2, 0.25–4 for an OpenAI-compatible voice): 1× when none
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
    /// Add Voice could not store the key in the Keychain (`SecretStoreError`). Nothing was
    /// saved.
    case secretStoreFailed
    /// The editor could not read the voice's key from the Keychain (`SecretStoreError`:
    /// before the first unlock, or an item that isn't a key), so it can't keep the key out
    /// of the row. Nothing was saved.
    case secretUnreadable
    /// `.unredactedSecret` when the key itself was typed into the name.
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
    /// The editable allowance of the first of those configs (PLAN 5.3, default 500,000);
    /// nil for an OpenAI-compatible server set to have none (decision 96).
    public var monthlyAllowance: Int?
    /// Listening hours the rest of the allowance buys at the voice's measured characters
    /// per second; nil when nothing has been measured or there is no allowance.
    public var hoursLeft: Double?
    /// The figures are the characters sent (an OpenAI-compatible server), not Azure's count,
    /// which also counts the voice settings each request carries.
    public var countsCharactersAsSent: Bool

    public init(
        id: String, configIDs: [String], period: UsagePeriod, totals: UsageTotals, monthlyAllowance: Int?,
        hoursLeft: Double?, countsCharactersAsSent: Bool = false
    ) {
        self.id = id
        self.configIDs = configIDs
        self.period = period
        self.totals = totals
        self.monthlyAllowance = monthlyAllowance
        self.hoursLeft = hoursLeft
        self.countsCharactersAsSent = countsCharactersAsSent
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
    /// Fall Back to On-Device Voice / 改用本地语音 (decision 97, default on).
    public var fallsBackToOnDeviceVoice: Bool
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
    /// Count Only Listening Time / 仅计算收听时长 (decision 119, default off): a minutes sleep
    /// timer counts down only while audio plays out.
    public var sleepTimerCountsListeningOnly: Bool
    /// Play with Other Apps / 与其他 App 同时播放 (decision 151, default off).
    public var playsWithOtherApps: Bool
    /// Book Volume / 朗读音量 (decision 151), in decibels, 0 by default.
    public var bookVolume: Double
    /// Button Style (requests-10 decision 66, arrows by default): read by the full player
    /// only.
    public var stepButtonStyle: StepButtonStyle
    /// Short Sentences (decision 92): `ShortUnitSkipping.shorterThan` and `limit`.
    public var shortUnitSeconds: Double
    public var shortUnitLimitSeconds: Double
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
        fallsBackToOnDeviceVoice: Bool = ListeningSettings.fallsBackToOnDeviceVoice.defaultValue,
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
        shortUnitSeconds: Double = ListeningSettings.shortUnitSeconds.defaultValue,
        shortUnitLimitSeconds: Double = ListeningSettings.shortUnitLimitSeconds.defaultValue,
        showsSentenceLyrics: Bool = ListeningSettings.showsSentenceLyrics.defaultValue,
        lyricLineWidth: Int = ListeningSettings.lyricLineWidth.defaultValue,
        sleepTimerCountsListeningOnly: Bool = ListeningSettings.sleepTimerCountsListeningOnly.defaultValue,
        playsWithOtherApps: Bool = ListeningSettings.playsWithOtherApps.defaultValue,
        bookVolume: Double = ListeningSettings.bookVolume.defaultValue
    ) {
        self.buffer = buffer
        self.localVoiceGrace = localVoiceGrace
        self.playStartGrace = playStartGrace
        self.fallsBackToOnDeviceVoice = fallsBackToOnDeviceVoice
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
        self.shortUnitSeconds = shortUnitSeconds
        self.shortUnitLimitSeconds = shortUnitLimitSeconds
        self.showsSentenceLyrics = showsSentenceLyrics
        self.lyricLineWidth = lyricLineWidth
        self.sleepTimerCountsListeningOnly = sleepTimerCountsListeningOnly
        self.playsWithOtherApps = playsWithOtherApps
        self.bookVolume = bookVolume
    }
}

/// One edit of the replacement rules (PLAN 6.10), as the rules screen makes it.
public enum RuleChange: Sendable, Equatable {
    /// Adds the rule at the end of the list, or puts it in place of the rule with its id.
    case save(ReplacementRule)
    case remove(id: UUID)
    /// Arranges the named rules among themselves (decision 121): they take, in the given
    /// order, the places in the list those same rules hold now; every other rule stays where
    /// it is. The Replacements page passes the ids of one of its sections, so a book's text
    /// rules and its pronunciations are each arranged without moving past the other's or
    /// past the rules for every book. Ids of no rule are ignored.
    case reorder([UUID])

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
        case .reorder(let ids):
            // As `ReplacementRuleRepository.reorder`: a permutation of the places the named
            // rules hold.
            let byID = Dictionary(rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var seen = Set<UUID>()
            let named = ids.filter { byID[$0] != nil && seen.insert($0).inserted }
            var next = named.makeIterator()
            return rules.map { rule in
                guard seen.contains(rule.id), let id = next.next() else { return rule }
                return byID[id] ?? rule
            }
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
