import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningScheduler
import ListeningShared
import Storage
import TTSControl
import TTSPlanning

// `ListeningSettingsValues` as Storage keeps it (one row per `ListeningSettings` key) and
// as the scheduler and the coordinator take it.
extension ListeningSettingsValues {
    /// Every setting as stored now (a missing or unreadable row reads as its default).
    static func load(from settings: SettingsRepository) async throws(StorageError) -> ListeningSettingsValues {
        ListeningSettingsValues(
            buffer: try await settings.value(for: ListeningSettings.buffer),
            localVoiceGrace: try await settings.value(for: ListeningSettings.localVoiceGrace),
            onDeviceSpeed: try await settings.value(for: ListeningSettings.onDeviceSpeed),
            localVoiceID: try await settings.value(for: ListeningSettings.localVoiceID),
            downloadsOnWiFiOnly: try await settings.value(for: ListeningSettings.downloadsOnWiFiOnly),
            speaksChapterTitles: try await settings.value(for: ListeningSettings.speaksChapterTitles),
            skipsFrontMatter: try await settings.value(for: ListeningSettings.skipsFrontMatter),
            usageReminderPercent: try await settings.value(for: ListeningSettings.usageReminderPercent),
            steps: try await settings.value(for: ListeningSettings.steps),
            playFirstOrder: try await settings.value(for: ListeningSettings.playFirstOrder),
            downloadNotifications: try await settings.value(for: ListeningSettings.downloadNotifications))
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
            localVoiceGrace: localVoiceGrace, speeds: VoiceSpeeds.of(configs, onDevice: onDeviceSpeed),
            localVoiceID: localVoiceID, speaksChapterTitles: speaksChapterTitles, skipsFrontMatter: skipsFrontMatter,
            steps: steps, behind: buffer.behind, playFirstOrder: playFirstOrder)
    }

    /// One `CombinedStream` source per stored setting, each observed through `storage`; the
    /// output is complete once every one has delivered.
    static func sources(_ settings: SettingsRepository, storage: StorageWatch) -> [CombinedStream.Source<SettingsFold>] {
        [
            follow(ListeningSettings.buffer, in: settings, storage) { $0.buffer = $1 },
            follow(ListeningSettings.localVoiceGrace, in: settings, storage) { $0.localVoiceGrace = $1 },
            follow(ListeningSettings.onDeviceSpeed, in: settings, storage) { $0.onDeviceSpeed = $1 },
            follow(ListeningSettings.localVoiceID, in: settings, storage) { $0.localVoiceID = $1 },
            follow(ListeningSettings.downloadsOnWiFiOnly, in: settings, storage) { $0.downloadsOnWiFiOnly = $1 },
            follow(ListeningSettings.speaksChapterTitles, in: settings, storage) { $0.speaksChapterTitles = $1 },
            follow(ListeningSettings.skipsFrontMatter, in: settings, storage) { $0.skipsFrontMatter = $1 },
            follow(ListeningSettings.usageReminderPercent, in: settings, storage) { $0.usageReminderPercent = $1 },
            follow(ListeningSettings.steps, in: settings, storage) { $0.steps = $1 },
            follow(ListeningSettings.playFirstOrder, in: settings, storage) { $0.playFirstOrder = $1 },
            follow(ListeningSettings.downloadNotifications, in: settings, storage) { $0.downloadNotifications = $1 },
        ]
    }

    private static func follow<Value>(
        _ key: SettingKey<Value>, in settings: SettingsRepository, _ storage: StorageWatch,
        _ assign: @escaping @Sendable (inout ListeningSettingsValues, Value) -> Void
    ) -> CombinedStream.Source<SettingsFold> {
        { update in
            for await value in storage.lasting({ settings.observe(key) }) {
                update { fold in
                    assign(&fold.values, value)
                    fold.delivered.insert(key.name)
                }
            }
        }
    }
}

extension VoiceSpeeds {
    /// Every config at its own speed (nil = 1×), configs no row names at 1×, and the
    /// on-device voice at `onDevice` (requests-6 decision 49).
    static func of(_ configs: [StoredCloudConfig], onDevice: Double) -> VoiceSpeeds {
        VoiceSpeeds(
            cloud: Dictionary(configs.map { ($0.id, $0.speed ?? PlaybackRate.normal) }, uniquingKeysWith: { first, _ in first }),
            fallback: PlaybackRate.normal, onDevice: onDevice)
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
