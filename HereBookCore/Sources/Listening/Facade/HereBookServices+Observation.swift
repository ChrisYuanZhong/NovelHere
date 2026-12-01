import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningScheduler
import Storage
import TTSConfig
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
    /// every change of the configs, of a key's usage or of the listening speed (the hours
    /// left are hours of listening at it, design-2 §1.7).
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
                                let totals = storage.lasting {
                                    usage.observeCurrentTotals(keyFingerprint: key.fingerprint, resetDay: key.resetDay)
                                }
                                // The speed of the key's voice is its config's own (requests-6
                                // decision 49): part of the key, so a new speed follows anew.
                                let rates = AsyncStream<Double> { continuation in
                                    continuation.yield(key.speed)
                                    continuation.finish()
                                }
                                await UsageKey.follow(totals: totals, rates: rates) { totals, rate in
                                    var pace: Double?
                                    if let voice = key.voice {
                                        pace = await UsageKey.pace(of: voice, rate: rate, scheduler: scheduler)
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
    /// suspended next. Entering the background and the foreground also go to the download
    /// runner (design-3 §5.1–5.2).
    public func handle(_ event: SystemEvent) async {
        await coordinator.handle(event)
        switch event {
        case .enteredBackground:
            database.diagnostics.flush()
            await downloadRunner.enteredBackground()
        case .enteredForeground:
            await downloadRunner.enteredForeground()
        default:
            break
        }
    }

    /// The scene became active at launch, with no background before it (the first launch
    /// into the foreground; `.enteredForeground` covers every later return): downloads
    /// paused as `appClosed` or `stoppedInBackground` continue, with no background task
    /// until a tap (design-3 §5.1, §5.5). Nothing is sent while a launch is in the background.
    public func sceneBecameActive() async {
        await downloadRunner.enteredForeground()
    }
}

/// One subscription key as the usage meter counts it: configs that share a key share a
/// ledger (`ConfigSecrets.keyFingerprint`), and the first of them in the user's order that
/// sets a reset day decides it (as `SchedulerConfig.usageResetDay` says).
struct UsageKey: Hashable, Sendable {
    let fingerprint: String
    let resetDay: Int
    /// The voice whose measured pace turns the rest of the allowance into hours: that of
    /// the first of the key's configs with a usable voice, at no speed (the usage is per
    /// voice; the pace depends on the speed, `pace(of:rate:scheduler:)`).
    let voice: VoiceFingerprint?
    /// That config's own speed (requests-6 decision 49), 1× without one.
    var speed: Double = PlaybackRate.normal

    /// Seconds of listening per character of `voice` at the listening speed `rate`
    /// (design-2 §1.7): the measured pace of the audio made at that speed when there is
    /// one, else the voice's measured 1× pace ÷ the speed (a Fixed Speed voice always
    /// speaks at 1×). Nil when nothing of the voice has been measured.
    static func pace(of voice: VoiceFingerprint, rate: Double, scheduler: SynthesisScheduler) async -> Double? {
        let speed = AzureVoiceConfig.supportsProsody(voice: voice.voice) ? PlaybackRate.normalized(rate) : 1
        let atSpeed = VoiceFingerprint(
            serviceFamily: voice.serviceFamily, voice: voice.voice, style: voice.style, pitch: voice.pitch,
            outputFormat: voice.outputFormat, serverRate: speed == PlaybackRate.normal ? nil : PlaybackRate.ssmlRate(speed))
        if let measured = await scheduler.measuredSecondsPerCharacter(of: atSpeed) { return measured }
        return await scheduler.measuredSecondsPerCharacter(of: voice).map { $0 / speed }
    }

    /// Calls `apply` with the latest totals and speed, after each change of either once both
    /// have arrived, one call after another, until the calling task is canceled.
    static func follow(
        totals: AsyncStream<UsageTotals>, rates: AsyncStream<Double>,
        apply: @Sendable (UsageTotals, Double) async -> Void
    ) async {
        enum Input: Sendable {
            case totals(UsageTotals)
            case rate(Double)
        }
        let (inputs, feed) = AsyncStream.makeStream(of: Input.self)
        let feeders = [
            Task { for await value in totals { feed.yield(.totals(value)) } },
            Task { for await value in rates { feed.yield(.rate(value)) } },
        ]
        var latestTotals: UsageTotals?
        var latestRate: Double?
        for await input in inputs {
            switch input {
            case .totals(let value): latestTotals = value
            case .rate(let value): latestRate = value
            }
            guard let latestTotals, let latestRate else { continue }
            await apply(latestTotals, latestRate)
        }
        for feeder in feeders { feeder.cancel() }
    }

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
            let voiced = configs.first { StoredConfigShape($0).azure != nil }
            return UsageKey(
                fingerprint: fingerprint, resetDay: configs.lazy.compactMap(\.usageResetDay).first ?? 1,
                voice: voiced.flatMap { StoredConfigShape($0).azure?.fingerprint },
                speed: PlaybackRate.normalized(voiced?.speed ?? PlaybackRate.normal))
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
