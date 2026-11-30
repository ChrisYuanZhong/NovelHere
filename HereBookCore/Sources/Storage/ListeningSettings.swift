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
    /// raw value, so a choice is never confused with a number of seconds.
    public static let localVoiceGrace = SettingKey("listening.localVoiceGrace", default: LocalVoiceGrace.default)

    /// Playback speed, within `PlaybackRate.range` (PLAN 6.9).
    public static let playbackRate = SettingKey("listening.playbackRate", default: PlaybackRate.normal)

    /// The on-device voice the user picked, by system identifier; nil = chosen
    /// automatically (PLAN 6.8).
    public static let localVoiceID = SettingKey<String?>("listening.localVoiceID", default: nil)

    /// "Buffer on Wi-Fi Only": off by default, so buffering uses cellular data too (owner, 2026-11-30).
    public static let downloadsOnWiFiOnly = SettingKey("listening.downloadsOnWiFiOnly", default: false)

    /// "Play First" / 优先播放 (FINAL v4): Current (the default) or Downloads. Stored as the
    /// choice's raw value; one this version does not know reads as the default.
    public static let playFirst = SettingKey("listening.playFirst", default: PlayFirst.default)

    /// "Notify Me" for downloads (design-3 §5.7): "Downloaded" and "Download paused"
    /// notifications, on by default.
    public static let downloadNotifications = SettingKey("downloads.notifications", default: true)

    /// Chapter titles are spoken, "default on" (PLAN 6.11).
    public static let speaksChapterTitles = SettingKey("listening.speaksChapterTitles", default: true)

    /// "Front matter is skipped when listening from the start" (PLAN 6.11).
    public static let skipsFrontMatter = SettingKey("listening.skipsFrontMatter", default: true)

    /// The usage reminder (PLAN 6.6): the percentage of the monthly allowance at which
    /// the user is told, nil for none, "off by default".
    public static let usageReminderPercent = SettingKey<Int?>("usage.reminderPercent", default: nil)

    /// 跳转步长 (PLAN 8): 后退 / 前进 (default 30 秒), 大步后退 / 大步前进 (5 分钟) and
    /// headphone next / previous (段). One row in the form of `StoredStepSettings`.
    public static let steps = SettingKey(
        "listening.steps", default: StepSettings(), stored: StoredStepSettings.init, value: \.settings)
}

/// How `StepSettings` is kept in its row of `settings`: Storage's own shape (a test pins
/// the stored text), each step and the track step read by themselves, so one this version
/// cannot read is its default and takes nothing else with it.
struct StoredStepSettings: Codable, Equatable {
    var skip: StoredStep?
    var bigSkip: StoredStep?
    /// `TrackStep.rawValue`.
    var track: String?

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
            switch kind {
            case .skip: (30, .second)
            case .bigSkip: (5, .minute)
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
        track = settings.track.rawValue
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        skip = try? container.decodeIfPresent(StoredStep.self, forKey: .skip)
        bigSkip = try? container.decodeIfPresent(StoredStep.self, forKey: .bigSkip)
        track = try? container.decodeIfPresent(String.self, forKey: .track)
    }

    var settings: StepSettings {
        StepSettings(
            skip: skip?.step(.skip) ?? StepSettings.defaultSkip,
            bigSkip: bigSkip?.step(.bigSkip) ?? StepSettings.defaultBigSkip,
            track: track.flatMap(TrackStep.init(rawValue:)) ?? StepSettings.defaultTrack)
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
