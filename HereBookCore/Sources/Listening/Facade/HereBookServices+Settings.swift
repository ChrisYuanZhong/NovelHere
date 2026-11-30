import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningScheduler
import Storage

// Settings (PLAN 6): the screens' view, saving, and the push to whoever a setting steers.
extension HereBookServices {
    /// Every listening setting: now and after every change.
    public func settings() -> AsyncStream<ListeningSettingsValues> {
        let sources = ListeningSettingsValues.sources(database.settings, storage: storage)
        return CombinedStream.make(SettingsFold(expected: sources.count), sources: sources, output: { $0.output })
    }

    /// Saves a setting of `ListeningSettings` and hands it to whoever it steers before
    /// returning: the buffer, Wi-Fi and Play First settings to the scheduler, the rest (Play
    /// First too) to the coordinator (the speed at once, the others from the next sentence),
    /// and the download notifications to the download runner.
    public func update<Value>(_ key: SettingKey<Value>, to value: Value) async throws(StorageError) {
        try await database.settings.set(value, for: key)
        await push(try await ListeningSettingsValues.load(from: database.settings))
    }

    /// A speed the coordinator took from a command (a remote `changePlaybackRate`, an App
    /// Intent, `PlaybackCoordinator.setRate`) is saved as the setting: the next launch
    /// starts with it, and the next push of another setting does not set the speed back.
    /// Called for every snapshot the coordinator publishes.
    ///
    /// The coordinator does not say where a speed came from, so it is told apart by value:
    /// a command's is one the facade neither gave it nor is giving it (`appliedRates`). The
    /// speed read is that of the coordinator's latest snapshot, not of the one that woke
    /// this call: a snapshot published by a command that held the coordinator's gate while
    /// a push waited for it still carries the speed from before the push.
    ///
    /// Nothing else follows from it here: the coordinator puts the speed in its demand, the
    /// scheduler asks every config at it, and the on-device voice renders at it (design-2
    /// §1.3, §1.4, §1.9).
    func keepRate() async {
        let rate = coordinator.snapshot.rate
        guard !appliedRates.contains(rate) else { return }
        try? await update(ListeningSettings.playbackRate, to: rate)
    }

    /// Hands the settings over, unless they are what was handed over last. The speed goes
    /// to the coordinator with the other preferences (`apply` with a new speed is a retune:
    /// the lazy cut while playing, design-2 §1.4); it reaches synthesis in its demand.
    func push(_ values: ListeningSettingsValues) async {
        let scheduler = scheduler
        await pushes.run { [weak self] in
            guard let self, let previous = await self.takeSettings(values) else { return }
            if previous?.scheduler != values.scheduler {
                await scheduler.setSettings(values.scheduler)
            }
            if previous?.preferences != values.preferences {
                await self.applyPreferences(values.preferences)
            }
            if previous?.downloadNotifications != values.downloadNotifications {
                await self.downloadRunner.setNotifications(values.downloadNotifications)
            }
        }
    }

    /// The settings pushed before `values`, which are now the pushed ones; nil when
    /// `values` are those already.
    private func takeSettings(_ values: ListeningSettingsValues) -> ListeningSettingsValues?? {
        guard values != pushedSettings else { return nil }
        defer { pushedSettings = values }
        return .some(pushedSettings)
    }

    /// `PlaybackCoordinator.apply`, which waits for the coordinator's gate, with its speed
    /// marked as the facade's from the call to the return.
    private func applyPreferences(_ preferences: ListeningPreferences) async {
        appliedRates.pending = preferences.rate
        await coordinator.apply(preferences)
        appliedRates = AppliedRates(settled: preferences.rate)
    }
}

/// The speeds the facade has given the coordinator: the one the last `apply` set
/// (`settled`) and, while an `apply` waits for the coordinator's gate, the one it brings
/// (`pending`). Any other speed the coordinator shows came from a command.
struct AppliedRates: Equatable {
    var settled: Double
    var pending: Double?

    func contains(_ rate: Double) -> Bool {
        rate == settled || rate == pending
    }
}

#if DEBUG
    extension HereBookServices {
        /// `-HBFakeActiveVoice fixed` (design-2 §16 item 1): every snapshot from now on
        /// reports `support` as the playing voice's speed support (`.fixed` shows the Fixed
        /// Speed state with the on-device voice); nil returns to the real one.
        public func overrideSpeedSupport(_ support: SpeedSupport?) async {
            await coordinator.overrideSpeedSupport(support)
        }
    }
#endif
