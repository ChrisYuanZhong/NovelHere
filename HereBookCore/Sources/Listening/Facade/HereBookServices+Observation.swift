import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import Storage
import TTSControl

// What the screens observe besides the library, configs and settings (PLAN 10), the
// diagnostics log (PLAN 12) and the system's events (PLAN 7).
extension HereBookServices {
    /// `PlaybackCoordinator.snapshots()`.
    public func nowPlaying() -> AsyncStream<NowPlayingSnapshot> {
        coordinator.snapshots()
    }

    /// Whether the database reads: the current state first, then every change. While it
    /// is `.unreadable` the other streams hold what they last read, and the facade tries
    /// again (`StorageWatch`).
    public func storageState() -> AsyncStream<StorageState> {
        storage.states()
    }

    /// One meter per key fingerprint in use, in the order of the configs: now and after
    /// every change of the configs or of a key's usage.
    public func usage() -> AsyncStream<[UsageMeter]> {
        let configs = storage.lasting { [repository = database.cloudConfigs] in repository.observe() }
        let usage = database.usage
        let storage = storage
        let scheduler = scheduler
        let dates = environment.dates
        return CombinedStream.make(
            UsageFold(),
            sources: [
                { update in
                    var followers: [UsageKey: Task<Void, Never>] = [:]
                    for await list in configs {
                        let keys = Set(UsageKey.keys(of: list))
                        for (key, follower) in followers where !keys.contains(key) {
                            follower.cancel()
                            followers[key] = nil
                        }
                        for key in keys where followers[key] == nil {
                            followers[key] = Task {
                                let stream = storage.lasting {
                                    usage.observeCurrentTotals(keyFingerprint: key.fingerprint, resetDay: key.resetDay)
                                }
                                for await totals in stream {
                                    var pace: Double?
                                    if let voice = key.voice {
                                        pace = await scheduler.measuredSecondsPerCharacter(of: voice)
                                    }
                                    let figures = UsageFold.Figures(totals: totals, secondsPerCharacter: pace)
                                    update { $0.figures[key] = figures }
                                }
                            }
                        }
                        update { fold in
                            fold.configs = list
                            fold.figures = fold.figures.filter { keys.contains($0.key) }
                        }
                    }
                    for follower in followers.values { follower.cancel() }
                },
            ],
            output: { $0.meters(now: dates.now()) })
    }

    /// Every installed on-device voice, grouped by language (PLAN 6.8); asks the system
    /// every time.
    public func onDeviceVoices() async -> [LocalVoiceGroup] {
        LocalVoiceSelection.groups(await environment.localVoices.installedVoices())
    }

    // MARK: - Diagnostics and lifecycle

    /// The diagnostics log as UTF-8 text, one event per line, oldest first (PLAN 12; no book
    /// text, no key).
    public func exportDiagnostics() async throws(StorageError) -> Data {
        Data(try await database.diagnostics.exportLines().joined(separator: "\n").utf8)
    }

    /// System events (PLAN 7) go to the coordinator, which gives the scheduler the triggers
    /// they stand for (foreground, protected data, the first event after a suspension). On
    /// entering the background the diagnostics log is written out, as the process may be
    /// suspended next.
    public func handle(_ event: SystemEvent) async {
        await coordinator.handle(event)
        if event == .enteredBackground {
            database.diagnostics.flush()
        }
    }
}

/// One subscription key as the usage meter counts it: configs that share a key share a
/// ledger (`ConfigSecrets.keyFingerprint`), and the first of them in the user's order that
/// sets a reset day decides it (as `SchedulerConfig.usageResetDay` says).
struct UsageKey: Hashable, Sendable {
    let fingerprint: String
    let resetDay: Int
    /// The voice whose measured pace turns the rest of the allowance into hours: that of
    /// the first of the key's configs with a usable voice.
    let voice: VoiceFingerprint?

    /// The keys of `configs`, in the order of their first config.
    static func keys(of configs: [StoredCloudConfig]) -> [UsageKey] {
        var order: [String] = []
        var members: [String: [StoredCloudConfig]] = [:]
        for config in configs {
            guard let fingerprint = config.keyFingerprint else { continue }
            if members[fingerprint] == nil { order.append(fingerprint) }
            members[fingerprint, default: []].append(config)
        }
        return order.map { fingerprint in
            let configs = members[fingerprint] ?? []
            return UsageKey(
                fingerprint: fingerprint, resetDay: configs.lazy.compactMap(\.usageResetDay).first ?? 1,
                voice: configs.lazy.compactMap { StoredConfigShape($0).azure?.fingerprint }.first)
        }
    }
}

/// What `usage()` has received: the configs, and per key its totals in the current period
/// and its voice's measured pace.
struct UsageFold: Sendable {
    struct Figures: Sendable {
        var totals: UsageTotals
        var secondsPerCharacter: Double?
    }

    /// Counted characters per character of text in the books HereBook is made for: a Han
    /// ideograph counts twice (PLAN 6.6). Markup and punctuation are left out of the estimate.
    static let countedPerCharacter = 2.0

    var configs: [StoredCloudConfig]?
    var figures: [UsageKey: Figures] = [:]

    /// The meters, once the configs and the totals of every key have arrived.
    func meters(now: Date) -> [UsageMeter]? {
        guard let configs else { return nil }
        var meters: [UsageMeter] = []
        for key in UsageKey.keys(of: configs) {
            guard let figures = figures[key] else { return nil }
            let members = configs.filter { $0.keyFingerprint == key.fingerprint }
            let allowance = members.first?.monthlyAllowance ?? ProviderLimitDefaults.monthlyAllowance
            let totals = figures.totals
            let left = max(allowance - totals.committed - totals.lost - totals.pending, 0)
            meters.append(UsageMeter(
                id: key.fingerprint, configIDs: members.map(\.id),
                period: UsagePeriod.containing(now, resetDay: key.resetDay), totals: totals,
                monthlyAllowance: allowance,
                hoursLeft: figures.secondsPerCharacter.map { Double(left) / Self.countedPerCharacter * $0 / 3_600 }))
        }
        return meters
    }
}
