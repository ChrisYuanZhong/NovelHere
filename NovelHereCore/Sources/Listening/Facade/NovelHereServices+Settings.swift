import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningScheduler
import ListeningShared
import Storage

// Settings (PLAN 6): the screens' view, saving, and the push to whoever a setting steers.
extension NovelHereServices {
    /// Every listening setting: now and after every change. Every reader shares one
    /// observation of the rows (launch step 6, `settingsValues`).
    public func settings() -> AsyncStream<ListeningSettingsValues> {
        settingsValues.subscribe()
    }

    /// The observation of every setting's row that `settingsValues` hands on.
    func observeSettings() -> AsyncStream<ListeningSettingsValues> {
        let sources = ListeningSettingsValues.sources(database.settings, storage: storage)
        return CombinedStream.make(SettingsFold(expected: sources.count), sources: sources, output: { $0.output })
    }

    /// Saves a setting of `ListeningSettings` and hands it to whoever it steers before
    /// returning: the buffer, Wi-Fi and Play First settings to the scheduler, the rest (Play
    /// First too) to the coordinator (the speed at once, the others from the next sentence),
    /// and the download notifications to the download runner.
    public func update<Value>(_ key: SettingKey<Value>, to value: Value) async throws(StorageError) {
        try await database.settings.set(value, for: key)
        latestSettings = latestSettings.setting(key, to: value)
        await push(latestSettings)
    }

    /// A speed the coordinator took from a command (the player's speed control, a remote
    /// `changePlaybackRate`, an App Intent: `PlaybackCoordinator.setRate`) is saved as that
    /// voice's speed (requests-6 decision 49): a cloud voice's in its config row
    /// (`CloudConfigRepository.setSpeed`, one column, so an editor save at the same moment
    /// keeps its other fields), the on-device voice's as `ListeningSettings.onDeviceSpeed`.
    /// The next launch starts with it, and the next push does not set it back. Called for
    /// every snapshot the coordinator publishes.
    ///
    /// The coordinator does not say where a speed came from, so it is told apart by value,
    /// per voice: a command's is one the facade neither gave it nor is giving it
    /// (`appliedSpeeds`). The speeds read are those of the coordinator's latest snapshot,
    /// not of the one that woke this call: a snapshot published by a command that held the
    /// coordinator's gate while a push waited for it still carries the speeds from before
    /// the push.
    ///
    /// Nothing else follows from it here: the coordinator puts the speeds in its demand, the
    /// scheduler asks each config at its own, and the on-device voice renders at its own
    /// (design-2 §1.3, §1.9).
    func keepSpeeds() async {
        let speeds = coordinator.snapshot.speeds
        for (voice, speed) in speeds.changes(from: appliedSpeeds.settled)
        where appliedSpeeds.pending?.speed(of: voice) != speed {
            // Taken as the facade's from now on, so the next snapshots don't write it again.
            appliedSpeeds.settled = appliedSpeeds.settled.setting(speed, for: voice)
            switch voice {
            case .cloud(let id):
                guard let index = storedConfigs.firstIndex(where: { $0.id == id }) else { continue }
                // The list in memory follows at once, so a push before the row's own
                // observation arrives does not set the speed back.
                storedConfigs[index].speed = speed
                try? await database.cloudConfigs.setSpeed(speed, id: id)
                await downloadRunner.refreshRecords()
            case .onDevice:
                try? await update(ListeningSettings.onDeviceSpeed, to: speed)
            }
        }
    }

    /// Hands the settings over, unless they are what was handed over last. The speeds go
    /// to the coordinator with the other preferences (`apply` with a new speed of the voice
    /// playing restarts its sentence, requests-6 decision 50); they reach synthesis in its
    /// demand.
    func push(_ values: ListeningSettingsValues) async {
        let scheduler = scheduler
        await pushes.run { [weak self] in
            guard let self, let previous = await self.takeSettings(values) else { return }
            if previous?.scheduler != values.scheduler {
                await scheduler.setSettings(values.scheduler)
            }
            await self.pushPreferences()
            if let previous, previous.playFirstOrder != values.playFirstOrder {
                // The records' notes are worded by Play First's order (decision 51).
                await self.downloadRunner.refreshRecords()
            }
            if previous?.downloadNotifications != values.downloadNotifications {
                await self.downloadRunner.setNotifications(values.downloadNotifications)
            }
        }
    }

    /// Gives the coordinator the preferences of the settings pushed and the configs as
    /// stored now (each voice's speed), unless they are what it was given last. Runs inside
    /// `pushes`.
    func pushPreferences() async {
        guard let settings = pushedSettings else { return }
        let preferences = settings.preferences(configs: storedConfigs)
        guard preferences != pushedPreferences else { return }
        pushedPreferences = preferences
        await applyPreferences(preferences)
    }

    /// The settings pushed before `values`, which are now the pushed ones; nil when
    /// `values` are those already.
    private func takeSettings(_ values: ListeningSettingsValues) -> ListeningSettingsValues?? {
        guard values != pushedSettings else { return nil }
        defer { pushedSettings = values }
        return .some(pushedSettings)
    }

    /// `PlaybackCoordinator.apply`, which waits for the coordinator's gate, with its speeds
    /// marked as the facade's from the call to the return.
    private func applyPreferences(_ preferences: ListeningPreferences) async {
        appliedSpeeds.pending = preferences.speeds
        await coordinator.apply(preferences)
        appliedSpeeds = AppliedSpeeds(settled: preferences.speeds)
    }
}

/// The speeds the facade has given the coordinator (requests-6 decision 49): those the last
/// `apply` set (`settled`) and, while an `apply` waits for the coordinator's gate, those it
/// brings (`pending`). Any other speed of a voice the coordinator shows came from a command.
struct AppliedSpeeds: Equatable {
    var settled: VoiceSpeeds
    var pending: VoiceSpeeds?
}

#if DEBUG
    extension NovelHereServices {
        /// `-NHFakeActiveVoice fixed` (design-2 §16 item 1): every snapshot from now on
        /// reports `support` as the playing voice's speed support (`.fixed` shows the Fixed
        /// Speed state with the on-device voice); nil returns to the real one.
        public func overrideSpeedSupport(_ support: SpeedSupport?) async {
            await coordinator.overrideSpeedSupport(support)
        }
    }
#endif
