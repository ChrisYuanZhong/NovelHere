import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSConfig
import TTSControl
import TTSPlanning

/// Numbers of the scheduler's own that no plan section names.
enum SchedulerTuning {
    /// Text requests one pass may start before it looks at the world again.
    static let textsPerRound = 4
    /// Chapters a pass reads ahead of the playhead's when the ones before are covered.
    static let chaptersAhead = 3
    /// While the store is held (a sink could not be opened, written or ended), it is
    /// checked this often, and at once after a play command or the retry tap
    /// (`SynthesisScheduler.checkHeldStore`).
    static let storeRetrySeconds: TimeInterval = 60
    /// Retention runs at most this often, after pieces are stored.
    static let retentionIntervalSeconds: TimeInterval = 60
    /// Azure's default format: 48 kbit/s, constant bit rate (docs/spikes/azure-measurements.md).
    /// Only the fallback of `bytesPerSecond(of:)` for a format name it cannot read.
    static let audioBytesPerSecond = 6000
    /// A voice's own seconds per character are used once its complete pieces hold this
    /// many characters; the seed before.
    static let measuredCharactersBeforeUse = 200
    /// The measured pace is kept inside this range (design-2 §1.7): seconds of audio per
    /// character at the speed the audio was made, so 2× speech (about 0.1) and 0.5× speech
    /// (about 0.4) both fit; at 2× the 1× seed of 0.2 is exactly build 1's floor.
    static let secondsPerCharacterRange = 0.05...0.8
    /// The first-byte fit's estimate is the p90 of a config's last this many 2xx answers ...
    static let firstByteSamples = 20
    /// ... once it has this many; the seed before.
    static let firstByteSamplesBeforeUse = 3
    /// After a path monitor is (re-)created, nothing is checked or sent until it reports,
    /// for at most this long (rule 1). A Play is no longer held by the seek debounce (F1),
    /// so without this its first pass would run on the `.unknown` path of a monitor that
    /// is about to report none. NWPathMonitor reports its current path at once.
    static let pathReportWaitSeconds: TimeInterval = 0.6

    /// Bytes per second of audio in a config's output format (design-2 §7.6): 6,000 at
    /// Standard (48 kbit/s), 12,000 at High, 4,000 at Data Saver. Provisional offsets of an
    /// arriving response are refreshed after one second of it, and the store's check
    /// writes as many bytes as the largest piece takes.
    static func bytesPerSecond(of azure: AzureVoiceConfig) -> Int {
        MP3StreamFormat(azureOutputFormat: azure.outputFormat)?.bytesPerSecond ?? audioBytesPerSecond
    }
}

// The planning pass: what is loaded before a decision, the decision, and acting on it with
// no suspension point between the gate's answer and `synthesize`.
extension SynthesisScheduler {
    /// One chapter as loaded for a pass: sentences, every voice's stored audio, the store's
    /// unsettled sinks.
    struct LoadedChapter: Sendable {
        let key: ChapterKey
        let sentences: [TTSSentence]
        let audio: [VoiceFingerprint: ChapterPlans.VoiceAudio]
        let unsettled: RangeSet<Int>
        /// `unsettled` per fingerprint of the voices loaded.
        var unsettledByFingerprint: [VoiceFingerprint: RangeSet<Int>] = [:]
        /// What a source ranked above Current covers (requests-6 decision 51); empty under
        /// the default order.
        var playsFromAbove = RangeSet<Int>()
    }

    private enum Acted {
        case sent(UInt64)
        case stopped
        /// A far-ahead request waits: it is the download's turn (design-3 §6.2).
        case heldForDownload
    }

    /// The voices playback may use, preferred first (`ChapterAudio.voices`).
    var playbackVoices: [ConfigRoster.Usable] {
        demand.voice == .onDevice ? [] : roster.voiceOrder(active: activeConfigID)
    }

    /// Runs planning until nothing more is asked for, then tells readers what changed and
    /// arms the timer. Serialized: a call while a pass runs asks it for one more round.
    func runPass() async {
        work.begin()
        defer { work.end() }
        guard !isPlanning else {
            passRequested = true
            return
        }
        isPlanning = true
        repeat {
            passRequested = false
            await planRound()
        } while passRequested
        isPlanning = false
        publishLink()
        armTimer()
    }

    /// Playback's passes, then the download's (design-3 §6.1, §6.2). The order is
    /// interactive, playback, the playing book's far-ahead buffer, then the download; while
    /// a background task is attached the far-ahead buffer and the download take turns for
    /// the `.download` class, one start each, so the task reports progress every piece or
    /// two. A far-ahead request held for the download's turn goes after all when the
    /// download starts nothing.
    private func planRound() async {
        gateWakeAt = nil
        limiterRetryAt = nil
        selectActiveConfig()
        noteVoiceOrder()
        let holdFarAhead = download?.isTaskAttached == true && downloadTurn
        let held = await planPlayback(holdingFarAhead: holdFarAhead)
        let started = await planDownload()
        if held, !started { _ = await planPlayback(holdingFarAhead: false) }
    }

    /// Playback's passes, up to `SchedulerTuning.textsPerRound` requests. True when a
    /// far-ahead request was held back for the download's turn.
    private func planPlayback(holdingFarAhead: Bool) async -> Bool {
        guard let bookID = demand.bookID, !forgottenBooks.contains(bookID), demand.activity.wantsAudio else { return false }
        await checkHeldStore(bookID: bookID)
        for _ in 0..<SchedulerTuning.textsPerRound {
            guard var chain = await loadChain(bookID: bookID) else { return false }
            if await announce(chain) {
                // Announcing waited: decide only on what is still current.
                guard let fresh = await loadChain(bookID: bookID) else { return false }
                chain = fresh
            }
            if let active = activeConfigID.flatMap(roster.usable), let pass = pass(for: active, handedOn: false, chain: chain) {
                publishBuffer(pass.bufferLevel(maxAheadSeconds: gate.lowerConfigCap(for: active.id)?.aheadSeconds))
            }
            guard mayPlan() else { return false }
            switch act(on: chain, holdingFarAhead: holdingFarAhead) {
            case .sent(let id): await finishSending(id)
            case .stopped: return false
            case .heldForDownload: return true
            }
        }
        return false
    }

    /// Whether anything may be planned now: playback wants audio from the cloud, a config
    /// can take it, the store can take it, the configs and the demand name the same
    /// revision (design-2 §8.3), and the seek debounce is over (for a Play or a retune: the
    /// seek budget has room, F1). None of this holds a download (design-3 §6.1), which has
    /// its own pass.
    private func mayPlan() -> Bool {
        guard demand.voice != .onDevice, activeConfigID != nil || !probeCandidates().isEmpty else { return false }
        if storeBlockedUntil != nil { return false }
        if awaitsPathReport || isSatelliteOnly { return false }
        if configsRevision != demand.configRevision { return false }
        guard debounceAllowsRequest() else { return false }
        if !bypassesDebounce { recordTrace(.debounceEnded) }
        return true
    }

    // MARK: - Deciding and acting (synchronous)

    /// Asks the configs in turn (higher ones that wait for a probe, the one in use, those
    /// ranges are handed on to) and acts on the first answer that is not "nothing".
    private func act(on chain: [LoadedChapter], holdingFarAhead: Bool = false) -> Acted {
        let now = self.now
        for pass in passes(for: chain) {
            switch pass.decide(gate: gate, now: now, report: latestReport) {
            case .nothing(let wakeAt, let hold):
                if let wakeAt { gateWakeAt = min(gateWakeAt ?? wakeAt, wakeAt) }
                if let hold { trace.noteHold(hold) }
            case .check(let permit):
                startCheck(permit)
                return .stopped
            case .text(let plan):
                if holdingFarAhead, plan.priority == .download { return .heldForDownload }
                return startText(plan, pass: pass).map(Acted.sent) ?? .stopped
            }
        }
        return .stopped
    }

    private func passes(for chain: [LoadedChapter]) -> [PlanningPass] {
        var passes = probeCandidates().compactMap { pass(for: $0, handedOn: false, chain: chain) }
        if let active = activeConfigID.flatMap(roster.usable), let pass = pass(for: active, handedOn: false, chain: chain) {
            passes.append(pass)
        }
        for voice in playbackVoices.dropFirst() {
            guard let config = roster.usable(voice.id), !heldForSecrets.contains(config.id),
                  let pass = pass(for: config, handedOn: true, chain: chain) else { continue }
            passes.append(pass)
        }
        return passes
    }

    /// The pass of one config over the chain. `handedOn`: only the ranges the voices
    /// before it gave nothing usable for are planned (nil when there are none).
    private func pass(for config: ConfigRoster.Usable, handedOn: Bool, chain: [LoadedChapter]) -> PlanningPass? {
        let voices = playbackVoices
        guard let voiceIndex = voices.firstIndex(where: { $0.fingerprint == config.fingerprint }) else { return nil }
        let views = chain.map { view(of: $0, voices: voices) }
        var anyHandedOn = false
        let chapters = views.map { view -> PlanningPass.Chapter in
            var excluded = view.excluded(forVoiceAt: voiceIndex)
            if handedOn {
                let handed = view.handedOn(toVoiceAt: voiceIndex)
                anyHandedOn = anyHandedOn || !handed.isEmpty
                excluded.formUnion(view.everything.subtracting(handed))
            }
            return PlanningPass.Chapter(
                view: view, voiceIndex: voiceIndex, excluded: Array(excluded.ranges),
                inFlight: Array(view.inFlight(forVoiceAt: voiceIndex).ranges))
        }
        guard !handedOn || anyHandedOn else { return nil }
        // Only flights of the config's current fingerprint count (design-2 §1.5): one of a
        // superseded speed or voice settings holds no share of the healthy cap.
        let own = flights.values.filter { $0.config.id == config.id && $0.config.fingerprint == config.fingerprint }
        return PlanningPass(
            config: config, planner: planner(for: config), handoff: HandoffPlanner(requestSize: requestSize(of: config)),
            listener: listener(), chapters: chapters,
            playbackRequestsInFlight: own.count { $0.priority != .download },
            downloadRequestsInFlight: own.count { $0.priority == .download },
            bufferingAllowance: settings.downloadsOnWiFiOnly
                ? NetworkAllowance(allowsCellular: false, allowsExpensive: false) : .unrestricted)
    }

    private func listener() -> PlanningPass.Listener {
        PlanningPass.Listener(
            activity: demand.activity, playhead: demand.playhead, playedSecondsInSentence: demand.playedSecondsInSentence,
            stayedSeconds: demand.stayedSeconds, previousSentenceRequested: demand.previousSentenceRequested,
            seekTarget: debouncer.target, seeksKeepComing: debouncer.seeksKeepComing(now: now),
            lastCheckRoundTrip: lastCheckRoundTrip, passedHandoff: passedHandoff(), ramp: currentRamp)
    }

    /// The demand's ramp, when it is about the open book.
    private var currentRamp: Ramp? {
        demand.bookID == nil ? nil : demand.ramp
    }

    /// The hand-off target the on-device voice has reached while it still speaks: its
    /// cloud piece came too late to be entered (PLAN 6.7 hand-off step 3).
    private func passedHandoff() -> HandoffPlanner.Target? {
        guard let (chapter, target) = handoffTarget, let local = demand.activity.localVoice,
              chapter.bookID == demand.bookID, chapter.chapterIndex == local.sentence.chapterIndex,
              local.sentence.sentenceIndex >= target.startSentence else { return nil }
        return target
    }

    /// Takes the limiter slot and the gate's token and hands the piece to the provider.
    /// Nil when the limiter or the gate refused; nothing was sent then.
    private func startText(_ plan: PlanningPass.TextPlan, pass: PlanningPass) -> UInt64? {
        let config = pass.config
        guard let resources = keys[config.keyFingerprint] else { return nil }
        let now = self.now
        let acquired = resources.limiter.tryAcquire(
            plan.requestClass, isPlaying: plan.isPlaying, bufferedSeconds: plan.bufferedSeconds,
            deficitSeconds: plan.deficitSeconds)
        guard case .granted(let slot) = acquired else {
            if case .refused(let at?) = acquired { limiterRetryAt = min(limiterRetryAt ?? at, at) }
            return nil
        }
        let counted = BillableCounter.count(text: plan.piece.ttsText, config: config.azure)
        guard let token = gate.beginText(
            plan.permit, characters: plan.piece.characterCount, isSingleSentence: plan.piece.sentences.count == 1,
            counted: counted, ticket: slot.ticket, now: now
        ) else {
            slot.refund()
            return nil
        }
        lastFlightID += 1
        let request = SynthesisRequest(
            token: token, text: plan.piece.ttsText, config: config.azure, secret: SecretReference(configID: config.id),
            network: plan.network)
        let receiver = FlightReceiver(work: work)
        flights[lastFlightID] = RequestFlight(
            id: lastFlightID, token: token, requestID: request.id, config: config, keys: resources, slot: slot,
            piece: plan.piece, priority: plan.priority, purpose: plan.permit.purpose, chapter: plan.chapter.chapter,
            sentences: plan.chapter.sentences, secondsPerCharacter: pass.planner.policy.secondsPerCharacter,
            handoff: plan.handoff, receiver: receiver)
        recordTrace(.permitGranted)
        if trace.wants(.requestSent, now: now) {
            trace.noteRequest(lastFlightID)
            recordTrace(.requestSent, flight: lastFlightID, characters: plan.piece.characterCount)
        }
        dependencies.provider.synthesize(request, to: receiver)
        _ = debouncer.start(
            now: now, bypassingDebounce: bypassesDebounce,
            countsTowardBudget: plan.isLadderStep && (currentRamp?.isRetune ?? false))
        if let handoff = plan.handoff { handoffTarget = (plan.chapter.chapter, handoff) }
        if plan.priority == .download, download?.isTaskAttached == true { downloadTurn = true }
        return lastFlightID
    }

    /// The reservation, then the request's pump: its events are handled from now on.
    func finishSending(_ id: UInt64) async {
        guard let flight = flights[id] else { return }
        let reservation = await flight.keys.ledger.reserve(billable: flight.token.counted)
        flights[id]?.reservation = reservation
        startPump(id)
    }

    // MARK: - Planners

    /// Seconds of audio per character for a voice at the speed its fingerprint names
    /// (design-2 §1.7: audio is made at the speed, so everything is in real seconds):
    /// - the rate-aware fingerprint's measured pace;
    /// - else the same voice's measured 1× pace ÷ the speed;
    /// - else the seed (0.200 s per character) ÷ the speed;
    /// kept inside `SchedulerTuning.secondsPerCharacterRange`.
    func secondsPerCharacter(for fingerprint: VoiceFingerprint) -> Double {
        let range = SchedulerTuning.secondsPerCharacterRange
        let pace = measuredPace(fingerprint) ?? AudioLengthModel.seed.perCharacter / Self.speed(of: fingerprint)
        return min(max(pace, range.lowerBound), range.upperBound)
    }

    /// The measured part of `secondsPerCharacter`: nil until the voice was heard enough.
    func measuredPace(_ fingerprint: VoiceFingerprint) -> Double? {
        let range = SchedulerTuning.secondsPerCharacterRange
        func pace(_ voice: VoiceFingerprint) -> Double? {
            guard let measured = measuredAudio[voice],
                  measured.characters >= SchedulerTuning.measuredCharactersBeforeUse else { return nil }
            let speech = measured.seconds - Double(measured.pieces) * AudioLengthModel.seed.perRequest
            return speech / Double(measured.characters)
        }
        let own = pace(fingerprint)
            ?? (fingerprint.serverRate == nil ? nil : pace(fingerprint.ignoringRate).map { $0 / Self.speed(of: fingerprint) })
        return own.map { min(max($0, range.lowerBound), range.upperBound) }
    }

    /// The speed a fingerprint's audio is made at: its prosody rate, 1 without one.
    static func speed(of fingerprint: VoiceFingerprint) -> Double {
        guard let rate = fingerprint.serverRate.flatMap(Double.init), rate.isFinite, rate > 0 else { return 1 }
        return rate
    }

    func policy(for fingerprint: VoiceFingerprint, firstRequestSize: Int = FirstRequestSize.defaultCharacters) -> BufferPolicy {
        #if DEBUG
        let aheadOverride = settings.aheadTargetOverrideSeconds
        #else
        let aheadOverride: TimeInterval? = nil
        #endif
        return BufferPolicy(
            settings: settings.buffer, speed: 1, secondsPerCharacter: secondsPerCharacter(for: fingerprint),
            isLowDataMode: latestReport?.isConstrained ?? false, firstRequestCharacters: firstRequestSize,
            aheadTargetOverrideSeconds: aheadOverride)
    }

    /// The config's later request size, under the DEBUG `-HBRequestSizeOverride`.
    func requestSize(of config: ConfigRoster.Usable) -> Int {
        #if DEBUG
        if let override = settings.requestSizeOverride { return min(config.config.requestSize, override) }
        #endif
        return config.config.requestSize
    }

    private func planner(for config: ConfigRoster.Usable) -> AheadPlanner {
        let later = requestSize(of: config)
        return AheadPlanner(
            policy: policy(for: config.fingerprint, firstRequestSize: min(config.config.firstRequestSize, later)),
            requestSize: later, audio: AudioLengthModel(perCharacter: secondsPerCharacter(for: config.fingerprint)),
            firstByteSeconds: firstByteEstimate(of: config.id))
    }

    /// The p90 of the config's recent first bytes (design-2 §2.3), the seed until it has
    /// a few.
    func firstByteEstimate(of configID: String) -> TimeInterval {
        guard let samples = firstBytes[configID], samples.count >= SchedulerTuning.firstByteSamplesBeforeUse else {
            return SynthesisSeeds.firstByteSeconds
        }
        let sorted = samples.sorted()
        let index = min(sorted.count - 1, Int((Double(sorted.count) * 0.9).rounded(.up)) - 1)
        return sorted[max(index, 0)]
    }

    /// A 2xx answer's first byte, for `firstByteEstimate`.
    func noteFirstByte(_ seconds: TimeInterval, configID: String) {
        guard seconds.isFinite, seconds >= 0 else { return }
        var samples = firstBytes[configID] ?? []
        samples.append(seconds)
        if samples.count > SchedulerTuning.firstByteSamples { samples.removeFirst(samples.count - SchedulerTuning.firstByteSamples) }
        firstBytes[configID] = samples
    }

    // MARK: - Loading

    /// The playhead's chapter and, while each is covered to its end and the ahead target
    /// is not reached, the chapters playback goes on with. Loaded again when something
    /// changed stored audio while it loaded.
    private func loadChain(bookID: String) async -> [LoadedChapter]? {
        for _ in 0..<3 {
            let revision = audioRevision
            var chain: [LoadedChapter] = []
            var key = ChapterKey(bookID: bookID, chapterIndex: demand.playhead.chapterIndex)
            while chain.count < SchedulerTuning.chaptersAhead {
                guard let loaded = await loadChapter(key, voices: playbackVoices) else { break }
                chain.append(loaded)
                guard wantsNextChapter(chain), let outline = await outline(bookID),
                      let next = outline.chapterToListen(after: key.chapterIndex, skippingFrontMatter: demand.skipsFrontMatter)
                else { break }
                key = ChapterKey(bookID: bookID, chapterIndex: next)
            }
            guard !chain.isEmpty else { return nil }
            if revision == audioRevision { return chain }
        }
        return nil
    }

    /// True when the chain is covered to its end and the ahead target lies beyond it.
    private func wantsNextChapter(_ chain: [LoadedChapter]) -> Bool {
        guard let active = activeConfigID.flatMap(roster.usable), let pass = pass(for: active, handedOn: false, chain: chain)
        else { return false }
        guard let levels = pass.levels() else { return false }
        return levels.frontier == nil && levels.plannedAheadSeconds < pass.planner.policy.aheadTargetSeconds
    }

    func loadChapter(_ key: ChapterKey, voices: [ConfigRoster.Usable]) async -> LoadedChapter? {
        guard let sentences = await sentences(of: key) else { return nil }
        var audio: [VoiceFingerprint: ChapterPlans.VoiceAudio] = [:]
        var unsettled = RangeSet<Int>()
        var unsettledByFingerprint: [VoiceFingerprint: RangeSet<Int>] = [:]
        for voice in voices where audio[voice.fingerprint] == nil {
            guard let voiceAudio = await voiceAudio(key, fingerprint: voice.fingerprint, sentences: sentences) else {
                return nil
            }
            audio[voice.fingerprint] = voiceAudio
            let open = await dependencies.audioStore.unsettledSentenceRanges(
                bookID: key.bookID, chapterIndex: key.chapterIndex, fingerprint: voice.fingerprint, sentences: sentences)
            var own = RangeSet<Int>()
            for range in open { own.insert(contentsOf: range) }
            unsettled.formUnion(own)
            unsettledByFingerprint[voice.fingerprint] = own
        }
        var loaded = LoadedChapter(key: key, sentences: sentences, audio: audio, unsettled: unsettled)
        loaded.unsettledByFingerprint = unsettledByFingerprint
        let above = Set(settings.playFirstOrder.above(.current))
        if !above.isEmpty {
            let fallbacks = await fallbacks(for: key, sentences: sentences, current: voices.first?.fingerprint)
            loaded.playsFromAbove = Self.covered(by: fallbacks.filter { above.contains($0.origin.source) }, sentences: sentences)
        }
        return loaded
    }

    /// The view the decision and `ChapterAudio` read: what was loaded, with the requests in
    /// flight as they are now, per fingerprint. Only a voice's own count as covered for it
    /// (design-2 §1.5, requests-6 §3.2): a flight of a superseded speed or voice settings,
    /// or of another voice, leaves its text a hole for the current one.
    func view(of loaded: LoadedChapter, voices: [ConfigRoster.Usable]) -> ChapterView {
        var byFingerprint: [VoiceFingerprint: RangeSet<Int>] = [:]
        for flight in flights.values where flight.chapter == loaded.key {
            byFingerprint[flight.config.fingerprint, default: RangeSet()].insert(contentsOf: flight.piece.sentenceRange)
        }
        return ChapterView(
            chapter: loaded.key, sentences: loaded.sentences,
            voices: voices.compactMap { voice in
                loaded.audio[voice.fingerprint].map {
                    ChapterView.Voice(
                        configID: voice.id, fingerprint: voice.fingerprint, coverage: $0.coverage, excluded: $0.excluded)
                }
            },
            unsettled: loaded.unsettled, unsettledByFingerprint: loaded.unsettledByFingerprint,
            inFlightByFingerprint: byFingerprint, nothingToSay: plans.nothingToSay[loaded.key] ?? RangeSet(),
            isLocalOnly: demand.voice == .onDevice || activeConfigID == nil, playsFromAbove: loaded.playsFromAbove)
    }

    private func outline(_ bookID: String) async -> BookOutline? {
        if let outline = plans.outlines[bookID] { return outline }
        guard let outline = try? await dependencies.bookText.outline(bookID: bookID) else { return nil }
        plans.store(outline)
        return outline
    }

    private func sentences(of chapter: ChapterKey) async -> [TTSSentence]? {
        let key = ChapterPlans.TextKey(chapter: chapter, speaksTitle: demand.speaksChapterTitles)
        if let sentences = plans.sentences(for: key) { return sentences }
        guard let prepared = try? await dependencies.bookText.chapter(bookID: chapter.bookID, index: chapter.chapterIndex)
        else { return nil }
        let sentences = prepared.sentences(speakingTitle: key.speaksTitle)
        plans.store(sentences, for: key)
        return sentences
    }

    private func voiceAudio(
        _ chapter: ChapterKey, fingerprint: VoiceFingerprint, sentences: [TTSSentence]
    ) async -> ChapterPlans.VoiceAudio? {
        let key = ChapterPlans.AudioKey(
            text: ChapterPlans.TextKey(chapter: chapter, speaksTitle: demand.speaksChapterTitles), fingerprint: fingerprint)
        if let audio = plans.audio(for: key) { return audio }
        let revision = audioRevision
        let store = dependencies.audioStore
        do {
            let coverage = try await store.coverage(
                bookID: chapter.bookID, chapterIndex: chapter.chapterIndex, fingerprint: fingerprint, sentences: sentences)
            let excluded = try await store.excludedSentenceRanges(
                bookID: chapter.bookID, chapterIndex: chapter.chapterIndex, fingerprint: fingerprint, sentences: sentences)
            let audio = ChapterPlans.VoiceAudio(
                coverage: coverage, excluded: RangeSet(excluded).union(plans.unrecordedExclusions(chapter, fingerprint)))
            if revision == audioRevision { plans.store(audio, for: key) }
            return audio
        } catch {
            return nil
        }
    }

    /// Stored audio or exclusions of a chapter changed.
    func audioChanged(in chapter: ChapterKey) {
        plans.forgetAudio(of: chapter)
        audioRevision += 1
    }
}
