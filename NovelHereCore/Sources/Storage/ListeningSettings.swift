import CoreModel
import Foundation
import ListeningContracts
import TTSControl
import TTSPlanning

/// The settings of the listening pipeline that PLAN 6 names, as keys for
/// `SettingsRepository`. Read by `Listening`, written by the settings screens.
///
/// Every default is one that already exists in the package or is stated in the plan; none
/// is decided here. The request size is not among them: it belongs to a config
/// (`StoredCloudConfig.requestSize`, PLAN 6.2).
public enum ListeningSettings {
    /// "向前缓冲", "向后保留", the size cap and the resume reserve (PLAN 6.3). One row in
    /// the form of `StoredBufferSettings`: a member another version of the app did not
    /// write reads as that member's default, the others as they were stored.
    public static let buffer = SettingKey(
        "listening.buffer", default: BufferSettings(),
        stored: StoredBufferSettings.init, value: \.settings)

    /// "缓冲用尽时" (PLAN 6.7): how long to wait for the cloud voice before the on-device
    /// voice speaks, `never` for "never use the on-device voice". Stored as the choice's
    /// raw value, so a choice is never confused with a number of seconds. Since decision 84
    /// a wait while playing on (the buffer running out while listening, the next chapter, a
    /// resume at an interruption's end); one after a command of the listener is
    /// `playStartGrace`.
    public static let localVoiceGrace = SettingKey("listening.localVoiceGrace", default: LocalVoiceGrace.default)

    /// "播放或跳转时" (When You Play or Jump, decision 84): how long a command of the listener
    /// (a Play, a move of the playhead, a change of speed or voice) with nothing stored
    /// where it starts waits for the cloud voice before the on-device voice speaks, until
    /// the command's first audio is heard; `never` as for `localVoiceGrace`. Stored as
    /// `localVoiceGrace` is. A new key: installs from before it read the default, 10 s.
    public static let playStartGrace = SettingKey("listening.playStartGrace", default: LocalVoiceGrace.playStartDefault)

    /// The one playback speed of builds before requests-6 (PLAN 6.9). Legacy: read only by
    /// the schema step v5, which gave every config and the on-device voice this speed;
    /// never written again, and the key is never reused.
    public static let playbackRate = SettingKey("listening.playbackRate", default: PlaybackRate.normal)

    /// The on-device voice's own speed (requests-6 decision 49), within `PlaybackRate.range`.
    /// Each cloud voice's speed is in its config row (`StoredCloudConfig.speed`).
    public static let onDeviceSpeed = SettingKey("listening.onDeviceSpeed", default: PlaybackRate.normal)

    /// The on-device voice the user picked, by system identifier; nil = chosen
    /// automatically (PLAN 6.8).
    public static let localVoiceID = SettingKey<String?>("listening.localVoiceID", default: nil)

    /// "Buffer on Wi-Fi Only": off by default, so buffering uses cellular data too (owner, 2026-11-30).
    public static let downloadsOnWiFiOnly = SettingKey("listening.downloadsOnWiFiOnly", default: false)

    /// "Play First" / 优先播放 as build 6 kept it (FINAL v4): Current or Downloads. Legacy:
    /// read only by the schema step v5 (`playFirstOrder`); never written again, and the key
    /// is never reused.
    public static let playFirst = SettingKey("listening.playFirst", default: PlayFirst.default)

    /// "Play First" / 优先播放 (requests-6 decision 51): the order of Current, Short-term
    /// Buffer and Downloads. Stored as a JSON array of raw values, each read by itself: an
    /// unknown one or a duplicate is dropped and a missing one appended in the default
    /// order; a row that is no array reads as the default.
    public static let playFirstOrder = SettingKey(
        "listening.playFirstOrder", default: PlayFirstOrder.default, stored: StoredPlayFirstOrder.init,
        value: \.order)

    /// "Notify Me" for downloads (design-3 §5.7): "Downloaded" and "Download paused"
    /// notifications, on by default.
    public static let downloadNotifications = SettingKey("downloads.notifications", default: true)

    /// Fall Back to On-Device Voice / 改用本地语音 (decision 97), default on. Off: while a
    /// server voice plays, NovelHere waits for its audio however long it takes, as with both
    /// waits at Never, and the on-device voice reads only when no server voice can be used.
    public static let fallsBackToOnDeviceVoice = SettingKey("listening.fallsBackToOnDeviceVoice", default: true)

    /// Chapter titles are spoken, "default on" (PLAN 6.11).
    public static let speaksChapterTitles = SettingKey("listening.speaksChapterTitles", default: true)

    /// Resume After Short Interruptions / 短暂中断后继续播放 (requests-8 decision 60), default
    /// off: an interruption of a few seconds that iOS ends without recommending a resume
    /// (getting out of the car) resumes anyway, unless the audio would play from the phone.
    public static let resumesAfterBriefInterruptions = SettingKey("listening.resumesAfterBriefInterruptions", default: false)

    /// Play with Other Apps / 与其他 App 同时播放 (decision 151), default off: the book goes on
    /// beside another app's music, video or game instead of one stopping the other.
    public static let playsWithOtherApps = SettingKey("listening.playsWithOtherApps", default: false)

    /// Book Volume / 朗读音量 (decision 151): decibels on top of the book's own level, within
    /// `bookVolumeRange`; heard only while Play with Other Apps is on.
    public static let bookVolume = SettingKey("listening.bookVolume", default: 0.0)
    /// 10 dB is about twice as loud: from under half to over double. A choice of ours, no
    /// property of a device.
    public static let bookVolumeRange = -12.0...12.0

    /// Count Only Listening Time / 仅计算收听时长 (decision 119), default off: a minutes sleep
    /// timer counts down only while audio plays out, and holds its time left while nothing
    /// is heard (paused, interrupted, stopped, ended, waiting for audio). Off, the minutes
    /// run on the clock whether audio plays or not.
    public static let sleepTimerCountsListeningOnly = SettingKey("listening.sleepTimerCountsListeningOnly", default: false)

    /// "Front matter is skipped when listening from the start" (PLAN 6.11).
    public static let skipsFrontMatter = SettingKey("listening.skipsFrontMatter", default: false)

    /// The usage reminder (PLAN 6.6): the percentage of the monthly allowance at which
    /// the user is told, nil for none, "off by default".
    public static let usageReminderPercent = SettingKey<Int?>("usage.reminderPercent", default: nil)

    /// 跳转步长 (PLAN 8): the buttons' and Siri's 后退 / 前进 (default 30 秒) and 跳回 / 跳过
    /// (5 分钟) (requests-9). One row in the form of `StoredStepSettings`.
    public static let steps = SettingKey(
        "listening.steps", default: StepSettings(), stored: StoredStepSettings.init, value: \.settings)

    /// Button Style / 按钮样式 (requests-10 decision 66): how the full player draws its Go Back
    /// / Go Forward pair, arrows by default. The look only; stored as the choice's raw value,
    /// and one this version does not know reads as the default.
    public static let stepButtonStyle = SettingKey("player.stepButtonStyle", default: StepButtonStyle.default)

    /// Short Sentences (decision 92): a sentence or paragraph shorter than this many seconds
    /// of 1× audio is passed over by sentence and paragraph steps back (`ShortUnitSkipping`); 0 is
    /// off.
    public static let shortUnitSeconds = SettingKey(
        "listening.shortUnitSeconds", default: ShortUnitSkipping.defaultShorterThan)
    /// Short Sentences (decision 92): how many seconds of 1× audio a run of short sentences
    /// passed over may add up to.
    public static let shortUnitLimitSeconds = SettingKey(
        "listening.shortUnitLimitSeconds", default: ShortUnitSkipping.defaultLimit)

    /// Show Sentence as Lyrics / 以歌词形式显示句子 (decision 75), on by default: the full
    /// player and Now Playing show the chapter over the sentence read aloud, like a song's
    /// title over its lyric; off, the book and its author as before.
    public static let showsSentenceLyrics = SettingKey("player.showsSentenceLyrics", default: true)
    /// Line Length (decision 75): how much of a long sentence Now Playing and the compact
    /// player show at a time, in fifths of a Latin character (a Chinese character is 11):
    /// 198, 18 Chinese characters or 40 Latin ones (`LyricLines.defaultWidth`).
    public static let lyricLineWidth = SettingKey("player.lyricLineWidth", default: 198)
}

/// How `PlayFirstOrder` is kept in its row of `settings`: an array of raw values, each read
/// by itself (`PlayFirstOrder(rawValues:)`).
struct StoredPlayFirstOrder: Codable, Equatable {
    var values: [String]

    init(_ order: PlayFirstOrder) {
        values = order.rawValues
    }

    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var values: [String] = []
        while !container.isAtEnd {
            // Not a string: skipped.
            if let value = try container.decode(Lenient<String>.self).value { values.append(value) }
        }
        self.values = values
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(values)
    }

    var order: PlayFirstOrder { PlayFirstOrder(rawValues: values) }
}

/// How `StepSettings` is kept in its row of `settings`: Storage's own shape (a test pins
/// the stored text), each step read by itself, so one this version cannot read is its
/// default and takes nothing else with it.
///
/// Siri's steps (`siriSkip`, `siriBigSkip`, requests-9) are new members. A row without
/// them (or with one this version cannot read) gives Siri the buttons' steps as read: Siri
/// used those before, so it moves as it did, and the first write keeps that copy. The
/// `track` member of earlier builds (the Previous / Next step) is ignored and never
/// written again; its name is not reused.
struct StoredStepSettings: Codable, Equatable {
    var skip: StoredStep?
    var bigSkip: StoredStep?
    var siriSkip: StoredStep?
    var siriBigSkip: StoredStep?

    /// One step: `{"amount":1,"unit":"sentence","amounts":{"second":45}}` (design-2 §3).
    ///
    /// `amount` and `unit` are the current unit and its amount, as build 1 wrote them, so
    /// an older build reads the same step. `amounts` holds the amounts set per unit, by
    /// `SkipUnit.rawValue`; each is read by itself, and a unit this version does not know
    /// is skipped.
    struct StoredStep: Codable, Equatable {
        var amount: Int?
        /// `SkipUnit.rawValue`.
        var unit: String?
        var amounts: [String: Int]?

        init(_ step: SkipStep) {
            amount = step.amount
            unit = step.unit.rawValue
            amounts = Dictionary(uniqueKeysWithValues: step.amounts.map { ($0.key.rawValue, $0.value) })
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            amount = try? container.decodeIfPresent(Int.self, forKey: .amount)
            unit = try? container.decodeIfPresent(String.self, forKey: .unit)
            amounts = (try? container.decodeIfPresent(LenientAmounts.self, forKey: .amounts))?.values
        }

        /// The step of `kind` this row holds; nil when it holds none.
        ///
        /// A row without `amounts` is build 1's. Its amount was kept across unit changes,
        /// so an amount equal to the old default under another unit (30 sentences, 5
        /// seconds) was carried over by that bug, not chosen: the unit gets its default.
        /// Any other amount was chosen for its unit.
        func step(_ kind: SkipStep.Kind) -> SkipStep? {
            let storedUnit = unit.flatMap(SkipUnit.init(rawValue:))
            if let amounts {
                var known: [SkipUnit: Int] = [:]
                for (name, value) in amounts {
                    if let unit = SkipUnit(rawValue: name) { known[unit] = value }
                }
                return SkipStep(kind, unit: storedUnit, amounts: known)
            }
            // Both members or nothing: an amount without its unit means nothing.
            guard let amount, let storedUnit else { return nil }
            let old = Self.buildOneDefault(kind)
            if amount == old.amount, storedUnit != old.unit {
                return SkipStep(kind, unit: storedUnit)
            }
            return SkipStep(amount: amount, unit: storedUnit, kind: kind)
        }

        /// Build 1's single default of each step, whatever the unit.
        static func buildOneDefault(_ kind: SkipStep.Kind) -> (amount: Int, unit: SkipUnit) {
            switch kind.buttonsKind {
            case .skip, .siriSkip: (30, .second)
            case .bigSkip, .siriBigSkip: (5, .minute)
            }
        }
    }

    /// A JSON object of amounts, each member read by itself: one that is not a number is
    /// skipped.
    struct LenientAmounts: Decodable {
        var values: [String: Int]

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: AnyKey.self)
            var values: [String: Int] = [:]
            for key in container.allKeys {
                if let value = try? container.decode(Int.self, forKey: key) { values[key.stringValue] = value }
            }
            self.values = values
        }
    }

    struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }

        init(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue: Int) {
            nil
        }
    }

    init(_ settings: StepSettings) {
        skip = StoredStep(settings.skip)
        bigSkip = StoredStep(settings.bigSkip)
        siriSkip = StoredStep(settings.siriSkip)
        siriBigSkip = StoredStep(settings.siriBigSkip)
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        skip = try? container.decodeIfPresent(StoredStep.self, forKey: .skip)
        bigSkip = try? container.decodeIfPresent(StoredStep.self, forKey: .bigSkip)
        siriSkip = try? container.decodeIfPresent(StoredStep.self, forKey: .siriSkip)
        siriBigSkip = try? container.decodeIfPresent(StoredStep.self, forKey: .siriBigSkip)
    }

    var settings: StepSettings {
        let storedSkip = skip?.step(.skip)
        let storedBigSkip = bigSkip?.step(.bigSkip)
        // A row from before requests-9 has the buttons' steps only: Siri moved by them, so
        // Siri keeps an exact copy of them. With no buttons' step stored, Siri's step is
        // Siri's default (decision 123).
        return StepSettings(
            skip: storedSkip ?? StepSettings.defaultSkip,
            bigSkip: storedBigSkip ?? StepSettings.defaultBigSkip,
            siriSkip: siriSkip?.step(.siriSkip) ?? storedSkip?.copied(as: .siriSkip) ?? StepSettings.defaultSiriSkip,
            siriBigSkip: siriBigSkip?.step(.siriBigSkip) ?? storedBigSkip?.copied(as: .siriBigSkip)
                ?? StepSettings.defaultSiriBigSkip)
    }
}

/// How `BufferSettings` is kept in its row of `settings`. The shape is Storage's own, so
/// it changes only when this type does (a test pins the stored text), and every member is
/// read by itself: one that is missing, or that this version cannot read, becomes the
/// default of `BufferSettings()` and the others keep the user's values. Falling back to
/// all defaults would shrink the size cap, and the next retention pass would delete audio
/// that was counted against quota.
struct StoredBufferSettings: Codable, Equatable {
    var aheadMinutes: Int?
    /// "audioMinutes" (with `behindMinutes`), "chapter" or "keepAll".
    var behind: String?
    var behindMinutes: Int?
    var sizeCapBytes: Int64?
    var resumeReserveSeconds: TimeInterval?

    init(_ settings: BufferSettings) {
        aheadMinutes = settings.aheadMinutes
        switch settings.behind {
        case let .audioMinutes(minutes):
            behind = "audioMinutes"
            behindMinutes = minutes
        case .chapter:
            behind = "chapter"
        case .keepAll:
            behind = "keepAll"
        }
        sizeCapBytes = settings.sizeCapBytes
        resumeReserveSeconds = settings.resumeReserveSeconds
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        aheadMinutes = try? container.decodeIfPresent(Int.self, forKey: .aheadMinutes)
        behind = try? container.decodeIfPresent(String.self, forKey: .behind)
        behindMinutes = try? container.decodeIfPresent(Int.self, forKey: .behindMinutes)
        sizeCapBytes = try? container.decodeIfPresent(Int64.self, forKey: .sizeCapBytes)
        resumeReserveSeconds = try? container.decodeIfPresent(TimeInterval.self, forKey: .resumeReserveSeconds)
    }

    var settings: BufferSettings {
        var settings = BufferSettings()
        if let aheadMinutes { settings.aheadMinutes = aheadMinutes }
        switch (behind, behindMinutes) {
        case let ("audioMinutes", minutes?): settings.behind = .audioMinutes(minutes)
        case ("chapter", _): settings.behind = .chapter
        case ("keepAll", _): settings.behind = .keepAll
        default: break
        }
        if let sizeCapBytes { settings.sizeCapBytes = sizeCapBytes }
        if let resumeReserveSeconds { settings.resumeReserveSeconds = resumeReserveSeconds }
        return settings
    }
}
