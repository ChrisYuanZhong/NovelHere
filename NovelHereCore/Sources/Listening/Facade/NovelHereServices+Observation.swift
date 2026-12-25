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
extension NovelHereServices {
    /// `PlaybackCoordinator.snapshots()`.
    public func nowPlaying() -> AsyncStream<NowPlayingSnapshot> {
        coordinator.snapshots()
    }

    /// Whether the database reads: the current state first, then every change. While it
    /// is `.unreadable` the other streams hold what they last read, until the facade takes
    /// them up again at the next return to the foreground (`StorageWatch`). No screen shows
    /// it (tests).
    func storageState() -> AsyncStream<StorageState> {
        storage.states()
    }

    /// One meter per key fingerprint in use, in the order of the configs: now and after
    /// every change of the configs or of a key's usage. The hours left are hours of
    /// listening at the speed of the key's voice (`UsageKey.speed`, design-2 §1.7).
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
                                for await totals in totals {
                                    let figures = await UsageFold.Figures(key, totals: totals, scheduler: scheduler)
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

    public func recordLifecycle(_ diagnostic: LifecycleDiagnostic) {
        database.diagnostics.record(.lifecycle(diagnostic))
    }

    /// Records that an App Intent ran (requests-9): which one, its option, how it ended and
    /// how long it took, so a device report shows whether Siri ran it at all.
    public func recordIntent(_ diagnostic: IntentDiagnostic) {
        database.diagnostics.record(.intent(diagnostic))
    }

    /// Records one of Apple's fonts matched (decision 79): at launch or on a tap, how it
    /// ended and how long it took.
    public func recordFont(_ diagnostic: FontDiagnostic) {
        database.diagnostics.record(.font(diagnostic))
    }

    /// The diagnostics log as UTF-8 text, one event per line, oldest first (PLAN 12; no book
    /// text, no key).
    public func exportDiagnostics() async throws(StorageError) -> Data {
        Data(try await database.diagnostics.exportLines().joined(separator: "\n").utf8)
    }

    /// System events (PLAN 7) go to the coordinator, which gives the scheduler the triggers
    /// they stand for (foreground, protected data, the first event after a suspension). On
    /// entering the background the diagnostics log is written out, as the process may be
    /// suspended next. Entering the background and the foreground also go to the download
    /// runner (design-3 §5.1–5.2), and stop or resume the restyle
    /// (`restyleBooksInBackground`). The foreground and protected data becoming available
    /// take up again the database observations a read failure ended (`StorageWatch`).
    public func handle(_ event: SystemEvent) async {
        switch event {
        case .enteredBackground: restyleSceneChanged(isInBackground: true)
        case .enteredForeground:
            restyleSceneChanged(isInBackground: false)
            storage.retake()
        case .protectedDataAvailable: storage.retake()
        default: break
        }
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
    /// paused as `appClosed` or `stoppedInBackground` continue in the foreground, with no
    /// request for background time, as at every return to the app (decision 115; design-3
    /// §5.1, §5.5). Nothing is sent while a launch is in the background.
    public func sceneBecameActive() async {
        storage.retake()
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
    /// (design-2 §1.7), as the meters, "Where am I" and the Download sheet count it: the
    /// measured pace of the audio made at that speed when there is one, else the voice's
    /// measured 1× pace ÷ the speed (a Fixed Speed voice always speaks at 1×). The speed is
    /// held to the voice's own range (`PlaybackRate.range(of:)`), so the fingerprint is the
    /// one the roster asks for. Nil when nothing of the voice has been measured.
    static func pace(of voice: VoiceFingerprint, rate: Double, scheduler: SynthesisScheduler) async -> Double? {
        let speed = voice.isFixedSpeed ? 1 : PlaybackRate.normalized(rate, in: PlaybackRate.range(of: voice))
        let atSpeed = VoiceFingerprint(
            serviceFamily: voice.serviceFamily, voice: voice.voice, style: voice.style, pitch: voice.pitch,
            outputFormat: voice.outputFormat, serverRate: speed == PlaybackRate.normal ? nil : PlaybackRate.ssmlRate(speed))
        if let measured = await scheduler.measuredSecondsPerCharacter(of: atSpeed) { return measured }
        return await scheduler.measuredSecondsPerCharacter(of: voice).map { $0 / speed }
    }

    /// This period's totals of a key, read off the main actor; nil when none are stored or
    /// they can't be read. A failed read is a `.storage(.readFailed)` line (PLAN §11).
    @concurrent
    static func totals(
        _ key: UsageRecordKey, usage: UsageRepository, diagnostics: any DiagnosticsSink
    ) async -> UsageTotals? {
        do {
            return try usage.loadTotals(for: key)
        } catch {
            diagnostics.record(.storage(StorageDiagnostic(.readFailed)))
            return nil
        }
    }

    /// The day a key's usage period starts: that of the first of its configs in the user's
    /// order that sets one (as `SchedulerConfig.usageResetDay` says), else 1.
    static func resetDay(of fingerprint: String, in configs: [StoredCloudConfig]) -> Int {
        configs.lazy.filter { $0.keyFingerprint == fingerprint }.compactMap(\.usageResetDay).first ?? 1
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
            let voiced = configs.lazy.compactMap { config in StoredConfigShape(config).voice.map { (config, $0) } }.first
            return UsageKey(
                fingerprint: fingerprint, resetDay: resetDay(of: fingerprint, in: configs),
                voice: voiced?.1.fingerprint, speed: PlaybackRate.normalized(voiced?.0.speed ?? PlaybackRate.normal))
        }
    }
}

/// What `usage()` has received: the configs, and per key its totals in the current period
/// and its voice's measured pace.
struct UsageFold: Sendable {
    struct Figures: Sendable {
        var totals: UsageTotals
        var secondsPerCharacter: Double?

        init(totals: UsageTotals, secondsPerCharacter: Double?) {
            self.totals = totals
            self.secondsPerCharacter = secondsPerCharacter
        }

        /// `key`'s totals with the pace of its voice at its speed (`UsageKey.pace`).
        init(_ key: UsageKey, totals: UsageTotals, scheduler: SynthesisScheduler) async {
            var pace: Double?
            if let voice = key.voice { pace = await UsageKey.pace(of: voice, rate: key.speed, scheduler: scheduler) }
            self.init(totals: totals, secondsPerCharacter: pace)
        }
    }

    var configs: [StoredCloudConfig]?
    var figures: [UsageKey: Figures] = [:]

    /// The meters, once the configs and the totals of every key have arrived.
    func meters(now: Date) -> [UsageMeter]? {
        guard let configs else { return nil }
        var meters: [UsageMeter] = []
        for key in UsageKey.keys(of: configs) {
            guard let figures = figures[key] else { return nil }
            let members = configs.filter { $0.keyFingerprint == key.fingerprint }
            // An OpenAI-compatible server counts the characters sent, and may have no
            // monthly allowance at all (decision 96).
            let countsAsSent = members.first.map { StoredConfigShape($0).openAICompatible != nil } ?? false
            let allowance: Int? = countsAsSent
                ? members.first?.monthlyAllowance
                : members.first?.monthlyAllowance ?? ProviderLimitDefaults.monthlyAllowance
            let totals = figures.totals
            // Every character counts once (decision 98); Azure's markup is left out of the
            // estimate.
            let hoursLeft: Double? = allowance.flatMap { allowance in
                let left = max(allowance - totals.committed - totals.lost - totals.pending, 0)
                return figures.secondsPerCharacter.map { Double(left) * $0 / 3_600 }
            }
            meters.append(UsageMeter(
                id: key.fingerprint, configIDs: members.map(\.id),
                period: UsagePeriod.containing(now, resetDay: key.resetDay), totals: totals,
                monthlyAllowance: allowance, hoursLeft: hoursLeft, countsCharactersAsSent: countsAsSent))
        }
        return meters
    }
}
