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
    /// returning: the buffer and Wi-Fi settings to the scheduler, the rest to the
    /// coordinator (the speed at once, the others from the next sentence).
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
    func keepRate() async {
        let rate = coordinator.snapshot.rate
        guard !appliedRates.contains(rate) else { return }
        try? await update(ListeningSettings.playbackRate, to: rate)
        await synthesize(at: rate)
    }

    /// A new listening speed: the configs go to the scheduler with it, and the sentence
    /// playing starts again so the audio after it is made at that speed.
    func synthesize(at speed: Double) async {
        guard abs(speed - synthesisSpeed) > 0.001 else { return }
        synthesisSpeed = speed
        LocalSpeechSpeed.current.withLock { $0 = speed }
        await push(storedConfigs)
        let snapshot = coordinator.snapshot
        guard snapshot.state == .playing || snapshot.state == .loading || snapshot.state == .waitingForNetwork,
              let sentence = snapshot.sentence else { return }
        try? await coordinator.seek(to: TextPosition(chapterIndex: sentence.chapterIndex, utf16Offset: sentence.utf16Range.lowerBound))
    }

    /// Hands the settings over, unless they are what was handed over last. A speed saved as
    /// the setting is synthesized at, as one taken from a command is (`keepRate`).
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
        }
        if let rate = pushedSettings?.preferences.rate { await synthesize(at: rate) }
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
