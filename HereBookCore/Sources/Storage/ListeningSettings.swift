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

    /// "Downloads default to Wi-Fi only" (PLAN 6.3).
    public static let downloadsOnWiFiOnly = SettingKey("listening.downloadsOnWiFiOnly", default: true)

    /// Chapter titles are spoken, "default on" (PLAN 6.11).
    public static let speaksChapterTitles = SettingKey("listening.speaksChapterTitles", default: true)

    /// "Front matter is skipped when listening from the start" (PLAN 6.11).
    public static let skipsFrontMatter = SettingKey("listening.skipsFrontMatter", default: true)

    /// The usage reminder (PLAN 6.6): the percentage of the monthly allowance at which
    /// the user is told, nil for none, "off by default".
    public static let usageReminderPercent = SettingKey<Int?>("usage.reminderPercent", default: nil)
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
