import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningScheduler
import ListeningShared
import Storage
import TTSConfig
import TTSControl
import TTSPlanning

// `ListeningSettingsValues` as Storage keeps it (one row per `ListeningSettings` key) and
// as the scheduler and the coordinator take it.
extension ListeningSettingsValues {
    /// One stored setting and the member it fills.
    struct Field: Sendable {
        let name: String
        /// Reads the row into its member.
        let load: @Sendable (SettingsRepository, inout ListeningSettingsValues) async throws(StorageError) -> Void
        /// The row's observation (through `storage`) as a source of `SettingsFold`.
        let source: @Sendable (SettingsRepository, StorageWatch) -> CombinedStream.Source<SettingsFold>
        /// Sets the member to a value of its type (a value of another type changes nothing).
        let assign: @Sendable (inout ListeningSettingsValues, any Sendable) -> Void

        init<Value>(_ key: SettingKey<Value>, _ member: WritableKeyPath<ListeningSettingsValues, Value> & Sendable) {
            name = key.name
            load = { (settings, values) throws(StorageError) in values[keyPath: member] = try await settings.value(for: key) }
            assign = { values, value in
                if let value = value as? Value { values[keyPath: member] = value }
            }
            source = { settings, storage in
                { update in
                    for await value in storage.lasting({ settings.observe(key) }) {
                        update { fold in
                            fold.values[keyPath: member] = value
                            fold.delivered.insert(key.name)
                        }
                    }
                }
            }
        }
    }

    /// Every member and its row: the one list `load` and `sources` follow.
    static let fields: [Field] = [
        Field(ListeningSettings.buffer, \.buffer),
        Field(ListeningSettings.localVoiceGrace, \.localVoiceGrace),
        Field(ListeningSettings.playStartGrace, \.playStartGrace),
        Field(ListeningSettings.fallsBackToOnDeviceVoice, \.fallsBackToOnDeviceVoice),
        Field(ListeningSettings.onDeviceSpeed, \.onDeviceSpeed),
        Field(ListeningSettings.localVoiceID, \.localVoiceID),
        Field(ListeningSettings.downloadsOnWiFiOnly, \.downloadsOnWiFiOnly),
        Field(ListeningSettings.speaksChapterTitles, \.speaksChapterTitles),
        Field(ListeningSettings.skipsFrontMatter, \.skipsFrontMatter),
        Field(ListeningSettings.steps, \.steps),
        Field(ListeningSettings.playFirstOrder, \.playFirstOrder),
        Field(ListeningSettings.downloadNotifications, \.downloadNotifications),
        Field(ListeningSettings.resumesAfterBriefInterruptions, \.resumesAfterBriefInterruptions),
        Field(ListeningSettings.sleepTimerCountsListeningOnly, \.sleepTimerCountsListeningOnly),
        Field(ListeningSettings.playsWithOtherApps, \.playsWithOtherApps),
        Field(ListeningSettings.bookVolume, \.bookVolume),
        Field(ListeningSettings.stepButtonStyle, \.stepButtonStyle),
        Field(ListeningSettings.shortUnitSeconds, \.shortUnitSeconds),
        Field(ListeningSettings.shortUnitLimitSeconds, \.shortUnitLimitSeconds),
        Field(ListeningSettings.showsSentenceLyrics, \.showsSentenceLyrics),
        Field(ListeningSettings.lyricLineWidth, \.lyricLineWidth),
    ]

    /// These values with `key`'s member set to `value`; the same values for a key that is
    /// not one of `fields`.
    func setting<Value>(_ key: SettingKey<Value>, to value: Value) -> ListeningSettingsValues {
        var values = self
        Self.fields.first { $0.name == key.name }?.assign(&values, value)
        return values
    }

    /// Every setting as stored now (a missing or unreadable row reads as its default).
    static func load(from settings: SettingsRepository) async throws(StorageError) -> ListeningSettingsValues {
        var values = ListeningSettingsValues()
        for field in fields {
            try await field.load(settings, &values)
        }
        return values
    }

    /// What the scheduler plans with (PLAN 6.3).
    var scheduler: SchedulerSettings {
        SchedulerSettings(buffer: buffer, downloadsOnWiFiOnly: downloadsOnWiFiOnly, playFirstOrder: playFirstOrder)
    }

    /// What the coordinator plays with, Play First included, with each cloud voice at its
    /// config's speed (`StoredCloudConfig.speed`, nil = 1×) and the on-device voice at
    /// `onDeviceSpeed` (requests-6 decision 49). The keep-ready window has no stored setting
    /// yet (PLAN 7): its default.
    func preferences(configs: [StoredCloudConfig]) -> ListeningPreferences {
        ListeningPreferences(
            localVoiceGrace: localVoiceGrace, playStartGrace: playStartGrace,
            fallsBackToOnDeviceVoice: fallsBackToOnDeviceVoice, speeds: VoiceSpeeds.of(configs, onDevice: onDeviceSpeed),
            localVoiceID: localVoiceID, speaksChapterTitles: speaksChapterTitles, skipsFrontMatter: skipsFrontMatter,
            steps: steps,
            shortUnits: ShortUnitSkipping(shorterThan: shortUnitSeconds, limit: shortUnitLimitSeconds),
            playFirstOrder: playFirstOrder,
            resumesAfterBriefInterruptions: resumesAfterBriefInterruptions, showsSentenceLyrics: showsSentenceLyrics,
            lyricLineWidth: lyricLineWidth, sleepTimerCountsListeningOnly: sleepTimerCountsListeningOnly,
            playsWithOtherApps: playsWithOtherApps, bookVolume: bookVolume)
    }

    /// One `CombinedStream` source per stored setting, each observed through `storage`; the
    /// output is complete once every one has delivered.
    static func sources(_ settings: SettingsRepository, storage: StorageWatch) -> [CombinedStream.Source<SettingsFold>] {
        fields.map { $0.source(settings, storage) }
    }
}

extension VoiceSpeeds {
    /// Every config at its own speed (nil = 1×) within its voice's range
    /// (`CloudVoiceConfig.speedRange`), configs no row names at 1×, and the on-device voice
    /// at `onDevice` (requests-6 decision 49).
    static func of(_ configs: [StoredCloudConfig], onDevice: Double) -> VoiceSpeeds {
        VoiceSpeeds(
            cloud: Dictionary(configs.map { ($0.id, $0.speed ?? PlaybackRate.normal) }, uniquingKeysWith: { first, _ in first }),
            fallback: PlaybackRate.normal, onDevice: onDevice,
            ranges: Dictionary(
                configs.compactMap { config in StoredConfigShape(config).voice.map { (config.id, $0.speedRange) } },
                uniquingKeysWith: { first, _ in first }))
    }
}

/// The settings as their observations have delivered them so far.
struct SettingsFold: Sendable {
    /// How many settings are observed.
    let expected: Int
    var values = ListeningSettingsValues()
    var delivered: Set<String> = []

    var output: ListeningSettingsValues? {
        delivered.count == expected ? values : nil
    }
}
