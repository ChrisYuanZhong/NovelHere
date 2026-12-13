import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSConfig
import TTSControl
import TTSPlanning

// The planning pass: what is loaded before a decision, the decision, and acting on it with
// no suspension point between the gate's answer and `synthesize`.
extension SynthesisScheduler {
    /// One chapter as loaded for a pass: sentences, every voice's stored audio, the store's
    /// unsettled sinks.
    struct LoadedChapter: Sendable {
        let key: ChapterKey
        /// The voices it was loaded for, in order: a pass plans on it only while they are
        /// still `playbackVoices` (`pass(for:handedOn:chain:)`).
        let voices: [VoiceFingerprint]
        let sentences: [TTSSentence]
        let audio: [VoiceFingerprint: ChapterPlans.VoiceAudio]
        /// The store's unsettled sinks per fingerprint of the voices loaded.
        let unsettledByFingerprint: [VoiceFingerprint: RangeSet<Int>]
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
            // What this round asks for is what planning wants now (`dropUnwantedChapterReads`).
            wantedChapters = [:]
            downloadAwaitsPathReport = false
            // A pass plans, whoever asked for it: also the task of a chapter read that was
            // started for an ask outside planning, which carries that ask's `isPlanned`.
            await ChapterAsk.$isPlanned.withValue(true) { await planRound() }
        } while passRequested
        isPlanning = false
        dropUnwantedChapterReads()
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
        awaitsAudioInFlight = false
        await measureBufferIfStale()
        selectActiveConfig()
        noteVoiceOrder()
        let holdFarAhead = download?.isTaskAttached == true && downloadTurn
        let held = await planPlayback(holdingFarAhead: holdFarAhead)
        let started = await planDownload()
        if held, !started { _ = await planPlayback(holdingFarAhead: false) }
    }

    /// The buffer level at a new place (another book, a seek), before a config is chosen
    /// with it (`selectActiveConfig`, `LinkStatus.rateLimitOutlastsBuffer`): also while
    /// paused, when no playback pass measures it.
    private func measureBufferIfStale() async {
        guard bufferIsStale else { return }
        bufferIsStale = false
        guard let bookID = demand.bookID, !forgottenBooks.contains(bookID) else { return }
        // While playback wants no audio, the chapters are waited for (a grace) but their
        // reads are not kept for the level: nothing would be planned with them, and a
        // chapter that a rule holds would be read for as long as the pause.
        let chain = await ChapterAsk.$isPlanned.withValue(demand.activity.wantsAudio) {
            await loadChain(bookID: bookID)
        }
        guard let chain else { return }
        publishLevel(of: chain)
    }

    /// Sends the buffer level of the config in use over `chain`.
    private func publishLevel(of chain: [LoadedChapter]) {
        guard let active = activeConfigID.flatMap(roster.usable), let pass = pass(for: active, handedOn: false, chain: chain)
        else { return }
        publishBuffer(pass.bufferLevel(maxAheadSeconds: gate.lowerConfigCap(for: active.id)?.aheadSeconds))
    }

    /// Playback's passes, up to `SchedulerTuning.textsPerRound` requests. True when a
    /// far-ahead request was held back for the download's turn.
    private func planPlayback(holdingFarAhead: Bool) async -> Bool {
        guard let bookID = demand.bookID, !forgottenBooks.contains(bookID), demand.activity.wantsAudio else {
            // Nothing is wanted for playback: no request of its classes waits for a slot and
            // holds the downloads back (`SlidingWindowRateLimiter.cancelWaiting`).
            for resources in keys.values { resources.limiter.cancelPlaybackWaits() }
            return false
        }
        await checkHeldStore(bookID: bookID)
        for _ in 0..<SchedulerTuning.textsPerRound {
            guard var chain = await loadChain(bookID: bookID) else { return false }
            if await announce(chain) {
                // Announcing waited: decide only on what is still current.
                guard let fresh = await loadChain(bookID: bookID) else { return false }
                chain = fresh
            }
            publishLevel(of: chain)
            rankFlights(chain)
            // What playback waits for is on its way: it has the link to itself until it
            // plays (decision 85). Nothing in flight is ever canceled or suspended for it.
            awaitsAudioInFlight = awaitsAudioInFlight(chain)
            guard !awaitsAudioInFlight, mayPlan() else { return false }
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

    /// Playback waits for the network (nothing plays, or the playhead has caught up with
    /// an answer still arriving) and the first sentence it needs from the playhead on is
    /// carried by a request in flight (`flightsPlayedNext`): the awaited piece. Until its
    /// audio is ahead of the playhead again (playback goes on, or the piece is stored) no
    /// other request starts, so that on a slow link it does not share the bandwidth (the
    /// owner: "is there a way to prioritize on the download that the user currently wants
    /// to play?").
    func awaitsAudioInFlight(_ chain: [LoadedChapter]) -> Bool {
        demand.activity.isWaitingForNetwork && flightsPlayedNext(chain)?.isEmpty == false
    }

    /// The requests in flight that carry what playback plays next, in the order it plays
    /// them: from the playhead on through the chain, the sentences with no stored audio of
    /// a playback voice (`playbackVoices`), each carried by a flight of one of those voices,
    /// up to the first one none carries. A flight of a superseded speed or voice cannot be
    /// played and is not among them. Empty when the first sentence needed is carried by
    /// none; nil for a chain loaded for other voices (`LoadedChapter.voices`).
    func flightsPlayedNext(_ chain: [LoadedChapter]) -> [UInt64]? {
        let voices = playbackVoices
        let fingerprints = voices.map(\.fingerprint)
        guard chain.allSatisfy({ $0.voices == fingerprints }) else { return nil }
        var next: [UInt64] = []
        for (index, loaded) in chain.enumerated() {
            let view = view(of: loaded, voices: voices)
            // The chapter's flights of those voices, oldest first, with what each brings.
            let carried = flights.values
                .filter { $0.chapter == loaded.key && fingerprints.contains($0.config.fingerprint) }
                .sorted { $0.id < $1.id }
                .map { (id: $0.id, sentences: $0.sentencesInFlight(in: view.sentences)) }
            var sentence = index == 0 && loaded.key.chapterIndex == demand.playhead.chapterIndex
                ? max(demand.playhead.sentenceIndex, 0) : 0
            while sentence < view.sentences.count {
                if view.sentences[sentence].isSkipped
                    || view.voices.contains(where: { $0.coverage.duration(ofSentence: sentence) != nil }) {
                    sentence += 1
                    continue
                }
                // The first of them that brings this sentence, and how far it brings without
                // a break (`RequestFlight.sentencesInFlight(in:)`).
                guard let (flight, run) = carried.lazy
                    .compactMap({ carried in carried.sentences.ranges.first { $0.contains(sentence) }.map { (carried.id, $0) } })
                    .first
                else { return next }
                if !next.contains(flight) { next.append(flight) }
                sentence = max(sentence + 1, run.upperBound)
            }
        }
        return next
    }

    /// Moves every request in flight to the transport hint that matches what the listener
    /// needs now (decision 85; with `RequestStart.hint`, which sets it at send, the one place
    /// the hint is decided): the first of `flightsPlayedNext` `.awaited`, whatever its class
    /// (the piece heard while it streams, waited for, or heard next; a jump into text a
    /// download is still bringing makes that download's request the one); the others
    /// `.ahead`, or `.background` for the far part of the ahead buffer (the download class);
    /// every other flight `.background`: the download's, and what the listener left
    /// (another place, another speed or voice). Only a hint (`TransportPriority`), changed
    /// on the running request (`CloudSpeechProvider.setPriority`); nothing is canceled or
    /// suspended. Nothing moves for a chain loaded for other voices.
    func rankFlights(_ chain: [LoadedChapter]) {
        guard let next = flightsPlayedNext(chain) else { return }
        for flight in flights.values.sorted(by: { $0.id < $1.id }) {
            let hint: TransportPriority = if flight.id == next.first {
                .awaited
            } else if next.contains(flight.id), flight.priority != .download {
                .ahead
            } else {
                .background
            }
            guard hint != flight.transportPriority else { continue }
            flights[flight.id]?.transportPriority = hint
            dependencies.provider.setPriority(hint, of: flight.requestID)
        }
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
    ///
    /// Nil too for a chain loaded for other voices than `playbackVoices`: a speed or voice
    /// change came while it loaded (the actor runs other calls at every suspension), so it
    /// holds no audio of the voices now in force, and planning on it would buy what may be
    /// stored. The change asks for another round, which loads the chain again.
    private func pass(for config: ConfigRoster.Usable, handedOn: Bool, chain: [LoadedChapter]) -> PlanningPass? {
        let voices = playbackVoices
        let fingerprints = voices.map(\.fingerprint)
        guard chain.allSatisfy({ $0.voices == fingerprints }),
              let voiceIndex = voices.firstIndex(where: { $0.fingerprint == config.fingerprint }) else { return nil }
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

    /// Starts playback's piece. Nil when the limiter or the gate refused; nothing was sent
    /// then.
    private func startText(_ plan: PlanningPass.TextPlan, pass: PlanningPass) -> UInt64? {
        let start = RequestStart(
            piece: plan.piece, config: pass.config, priority: plan.priority, chapter: plan.chapter.chapter,
            sentences: plan.chapter.sentences, network: plan.network, isPlaying: plan.isPlaying,
            bufferedSeconds: plan.bufferedSeconds, deficitSeconds: plan.deficitSeconds, handoff: plan.handoff)
        guard let (id, request, receiver) = beginRequest(start, permit: plan.permit) else { return nil }
        let now = self.now
        recordTrace(.permitGranted)
        if trace.wants(.requestSent, now: now) {
            trace.noteRequest(id)
            recordTrace(.requestSent, flight: id, characters: plan.piece.characterCount)
        }
        dependencies.provider.synthesize(request, to: receiver)
        _ = debouncer.start(
            now: now, bypassingDebounce: bypassesDebounce,
            countsTowardBudget: plan.isLadderStep && (currentRamp?.isRetune ?? false))
        if let handoff = plan.handoff { handoffTarget = (plan.chapter.chapter, handoff) }
        if plan.priority == .download, download?.isTaskAttached == true { downloadTurn = true }
        return id
    }

    /// Takes the limiter slot and the gate's token and records the flight, for playback's
    /// requests and the download's alike. The caller hands the request to the provider at
    /// once, with no suspension point in between. Nil when the limiter or the gate refused;
    /// nothing was sent then.
    func beginRequest(
        _ start: RequestStart, permit: TextPermit<String>
    ) -> (id: UInt64, request: SynthesisRequest, receiver: FlightReceiver)? {
        let config = start.config
        guard let resources = keys[config.keyFingerprint] else { return nil }
        let now = self.now
        let acquired = resources.limiter.tryAcquire(
            start.requestClass, isPlaying: start.isPlaying, bufferedSeconds: start.bufferedSeconds,
            deficitSeconds: start.deficitSeconds)
        guard case .granted(let slot) = acquired else {
            if case .refused(let at?) = acquired { limiterRetryAt = min(limiterRetryAt ?? at, at) }
            return nil
        }
        let piece = start.piece
        let counted = config.voice.countedCharacters(for: piece.ttsText)
        guard let token = gate.beginText(
            permit, characters: piece.characterCount, isSingleSentence: piece.sentences.count == 1, counted: counted,
            ticket: slot.ticket, now: now
        ) else {
            slot.refund()
            return nil
        }
        lastFlightID += 1
        let request = SynthesisRequest(
            token: token, text: piece.ttsText, config: config.voice, secret: SecretReference(configID: config.id),
            network: start.network, priority: start.transportPriority)
        let receiver = FlightReceiver(work: work)
        flights[lastFlightID] = RequestFlight(
            id: lastFlightID, token: token, requestID: request.id, config: config, keys: resources, slot: slot,
            piece: piece, priority: start.priority, purpose: permit.purpose, chapter: start.chapter,
            sentences: start.sentences, secondsPerCharacter: secondsPerCharacter(for: config.fingerprint), sentAt: now,
            handoff: start.handoff, receiver: receiver, transportPriority: request.priority, downloadID: start.downloadID)
        return (lastFlightID, request, receiver)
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
            settings: settings.buffer, synthesisSpeed: Self.speed(of: fingerprint),
            secondsPerCharacter: secondsPerCharacter(for: fingerprint),
            isLowDataMode: latestReport?.isConstrained ?? false, firstRequestCharacters: firstRequestSize,
            aheadTargetOverrideSeconds: aheadOverride)
    }

    /// The config's later request size, under the DEBUG `-NHRequestSizeOverride`, and no
    /// larger than the provider's audio per request allows at the voice's speed and pace
    /// (`CloudVoiceConfig.maxAudioSecondsPerRequest`: Azure's 10 minutes). The pace is the
    /// slower of the measured one and the seed's, so a voice measured on faster text still
    /// stays under it.
    func requestSize(of config: ConfigRoster.Usable) -> Int {
        var size = config.config.requestSize
        #if DEBUG
        if let override = settings.requestSizeOverride { size = min(size, override) }
        #endif
        if let budget = config.voice.maxAudioSecondsPerRequest {
            let fingerprint = config.fingerprint
            let pace = max(
                secondsPerCharacter(for: fingerprint), AudioLengthModel.seed.perCharacter / Self.speed(of: fingerprint))
            size = min(size, max(RequestSize.range.lowerBound, Int(budget / pace)))
        }
        return size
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
        for _ in 0..<SchedulerTuning.chainLoadAttempts {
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
        guard let sentences = await sentences(of: key),
              let audio = await voiceAudio(key, fingerprints: voices.map(\.fingerprint), sentences: sentences)
        else { return nil }
        var unsettledByFingerprint: [VoiceFingerprint: RangeSet<Int>] = [:]
        for fingerprint in audio.keys {
            let open = await dependencies.audioStore.unsettledSentenceRanges(
                bookID: key.bookID, chapterIndex: key.chapterIndex, fingerprint: fingerprint, sentences: sentences)
            var own = RangeSet<Int>()
            for range in open { own.insert(contentsOf: range) }
            unsettledByFingerprint[fingerprint] = own
        }
        var loaded = LoadedChapter(
            key: key, voices: voices.map(\.fingerprint), sentences: sentences, audio: audio,
            unsettledByFingerprint: unsettledByFingerprint)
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
            // In the chapter's sentences as they are now (decision 121, `RequestFlight.sentencesInFlight(in:)`).
            byFingerprint[flight.config.fingerprint, default: RangeSet()]
                .formUnion(flight.sentencesInFlight(in: loaded.sentences))
        }
        return ChapterView(
            chapter: loaded.key, sentences: loaded.sentences,
            voices: voices.compactMap { voice in
                loaded.audio[voice.fingerprint].map {
                    ChapterView.Voice(
                        configID: voice.id, fingerprint: voice.fingerprint, coverage: $0.coverage, excluded: $0.excluded,
                        onDeviceOnly: $0.onDeviceOnly)
                }
            },
            unsettledByFingerprint: loaded.unsettledByFingerprint,
            inFlightByFingerprint: byFingerprint, nothingToSay: plans.nothingToSay[loaded.key] ?? RangeSet(),
            isLocalOnly: demand.voice == .onDevice || activeConfigID == nil, playsFromAbove: loaded.playsFromAbove)
    }

    /// The book's outline, read once and kept until a `BookTextChange` names the book. One
    /// read while such a change passed is not kept, and is read again (`sentences(of:)`).
    private func outline(_ bookID: String) async -> BookOutline? {
        while true {
            if let outline = plans.outlines[bookID] { return outline }
            let generation = textGeneration
            let outline: BookOutline
            do {
                outline = try await dependencies.bookText.outline(bookID: bookID)
            } catch {
                noteTextReadFailed(error)
                return nil
            }
            guard generation == textGeneration else { continue }
            textReadFailureRecorded = false
            plans.store(outline)
            return outline
        }
    }

    /// The chapter's sentences, read once and kept until a `BookTextChange` names the book.
    ///
    /// The scheduler is reentrant at the read: a change of the book's text (decision 121: a
    /// text replacement may split the chapter otherwise) can be handled while it waits, and
    /// the chapter that comes back may have been served before the change. Kept, it would be
    /// planned, announced and recorded in the indices of a split the coordinator no longer
    /// holds, which refuses all audio of it (`BookSession.isOfSplit`), until the next
    /// change. So a chapter read across a change (`textGeneration`) is not kept and is read
    /// again, as the download's chapters are (`downloadGeneration`); once per change, so it
    /// ends.
    ///
    /// Nil too for a chapter that is still being made (`chapterForPlanning`): the pass goes
    /// on without it, and the one that follows its arrival plans it.
    private func sentences(of chapter: ChapterKey) async -> [TTSSentence]? {
        while true {
            let key = ChapterPlans.TextKey(chapter: chapter, speaksTitle: demand.speaksChapterTitles)
            if let sentences = plans.sentences(for: key) { return sentences }
            let generation = textGeneration
            let prepared: PreparedChapter
            switch await chapterForPlanning(chapter, urgency: .readAhead) {
            case .success(let read):
                prepared = read
            case .failure(let error):
                noteTextReadFailed(error)
                return nil
            case nil:
                // Still waiting for the book's replacements: planned when it is there.
                return nil
            }
            guard generation == textGeneration else { continue }
            textReadFailureRecorded = false
            let sentences = prepared.sentences(speakingTitle: key.speaksTitle)
            plans.store(sentences, for: key)
            alignPlayhead()
            return sentences
        }
    }

    /// Puts `demand.playhead` on the sentence that holds the stored place the coordinator
    /// gave with it (`ListeningDemand.playheadStoredOffset`, decision 121), when the index
    /// does not name a sentence that starts there in the chapter's sentences as the scheduler
    /// holds them: the two sides hold other splits of the chapter for a moment after a text
    /// replacement changed, whichever hears of it first, and an index of the one names
    /// another sentence in the other. Planning, the buffer level, the ranking of flights and
    /// retention then count from the sentence the listener is at, not from one some sentences
    /// before or after it. By the coordinator's own rule
    /// (`PreparedChapter.sentenceIndex(in:containingStored:)`), so both agree once both hold
    /// the new split. Nothing to do while the index and the place agree, which is always but
    /// in that moment, nor before the chapter's sentences are read (`sentences(of:)` calls
    /// this when they are).
    func alignPlayhead() {
        guard let bookID = demand.bookID, let offset = demand.playheadStoredOffset else { return }
        let key = ChapterPlans.TextKey(
            chapter: ChapterKey(bookID: bookID, chapterIndex: demand.playhead.chapterIndex),
            speaksTitle: demand.speaksChapterTitles)
        guard let sentences = plans.sentences[key] else { return }
        let index = demand.playhead.sentenceIndex
        if sentences.indices.contains(index) {
            guard sentences[index].storedRange.lowerBound != offset else { return }
        } else if index >= sentences.count, offset >= sentences.last?.storedRange.upperBound ?? 0 {
            // Past the chapter's last sentence in both.
            return
        }
        demand.playhead.sentenceIndex = PreparedChapter.sentenceIndex(in: sentences, containingStored: offset) ?? 0
    }

    /// Planning buys nothing for text it cannot read. The catalog or the text file failing
    /// is a `.storage(.readFailed)` line (PLAN §11), once until a read succeeds again; a
    /// book deleted meanwhile, a chapter past its end, or a read given up is no failure.
    private func noteTextReadFailed(_ error: BookTextError) {
        switch error {
        case .storage, .textUnavailable:
            guard !textReadFailureRecorded else { return }
            textReadFailureRecorded = true
            dependencies.diagnostics.record(.storage(StorageDiagnostic(.readFailed)))
        case .unknownBook, .chapterOutOfRange, .resourceNotFound, .replacementsUnfinished:
            break
        }
    }

    /// The stored audio and exclusions of `fingerprints` in a chapter: what `plans` keeps
    /// until that chapter's audio changes, and one store read for the rest. Nil when the
    /// store can't be read.
    private func voiceAudio(
        _ chapter: ChapterKey, fingerprints: [VoiceFingerprint], sentences: [TTSSentence]
    ) async -> [VoiceFingerprint: ChapterPlans.VoiceAudio]? {
        let text = ChapterPlans.TextKey(chapter: chapter, speaksTitle: demand.speaksChapterTitles)
        var result: [VoiceFingerprint: ChapterPlans.VoiceAudio] = [:]
        var missing: [VoiceFingerprint] = []
        for fingerprint in fingerprints where result[fingerprint] == nil && !missing.contains(fingerprint) {
            if let kept = plans.audio(for: ChapterPlans.AudioKey(text: text, fingerprint: fingerprint)) {
                result[fingerprint] = kept
            } else {
                missing.append(fingerprint)
            }
        }
        let revision = audioRevision
        guard let read = await readVoiceAudio(chapter, fingerprints: missing, sentences: sentences) else { return nil }
        for (fingerprint, audio) in read {
            result[fingerprint] = audio
            if revision == audioRevision { plans.store(audio, for: ChapterPlans.AudioKey(text: text, fingerprint: fingerprint)) }
        }
        return result
    }

    /// What `fingerprints` stored in a chapter, from one read of the store: each voice's
    /// coverage, its exclusions, and what it is not asked for again in this process
    /// (`ChapterPlans.onDeviceOnly`). Nil when the store can't be read.
    func readVoiceAudio(
        _ chapter: ChapterKey, fingerprints: [VoiceFingerprint], sentences: [TTSSentence]
    ) async -> [VoiceFingerprint: ChapterPlans.VoiceAudio]? {
        guard !fingerprints.isEmpty else { return [:] }
        guard let stored = try? await dependencies.audioStore.storedAudio(
            bookID: chapter.bookID, chapterIndex: chapter.chapterIndex, fingerprints: fingerprints, sentences: sentences)
        else { return nil }
        return stored.reduce(into: [:]) { result, entry in
            result[entry.key] = ChapterPlans.VoiceAudio(
                coverage: entry.value.coverage, excluded: RangeSet(entry.value.excluded),
                onDeviceOnly: plans.onDeviceOnly(chapter, entry.key))
        }
    }

    /// Stored audio or exclusions of a chapter changed: what was read about it is read
    /// again.
    func audioChanged(in chapter: ChapterKey) {
        plans.forgetAudio(of: chapter)
        downloadChapters.forgetAudio(of: chapter)
        forgetFallbacks { $0.text.chapter == chapter }
        audioRevision += 1
    }

    /// Stored audio of a book (nil: of every book) may have changed in any chapter.
    func audioChanged(inBook bookID: String?) {
        plans.forgetAudio(ofBook: bookID)
        downloadChapters.forgetAudio(ofBook: bookID)
        forgetFallbacks { bookID == nil || $0.text.chapter.bookID == bookID }
        audioRevision += 1
    }
}

/// A text request about to start (`SynthesisScheduler.beginRequest`): the piece, who it is
/// for and what the limiter is told.
struct RequestStart {
    let piece: PlannedPiece
    let config: ConfigRoster.Usable
    let priority: PlanningPriority
    let chapter: ChapterKey
    /// The chapter's sentences the piece was planned from.
    let sentences: [TTSSentence]
    let network: NetworkAllowance
    let isPlaying: Bool
    var bufferedSeconds: TimeInterval = .infinity
    var deficitSeconds: TimeInterval = 0
    var handoff: HandoffPlanner.Target?
    /// Set for a request of the running download.
    var downloadID: DownloadID?

    var requestClass: RequestClass {
        switch priority {
        case .interactive: .interactive
        case .playback: .playback
        case .download: .download
        }
    }

    /// The transport's hint at send (decision 85; with `SynthesisScheduler.rankFlights`,
    /// which moves it while the request runs, the one place it is decided): an interactive
    /// piece is what the listener waits for or will hear while it streams, a playback piece
    /// is bought ahead, a download-class piece (the far part of the ahead buffer, the
    /// download) can wait the longest.
    var transportPriority: TransportPriority { Self.hint(for: priority) }

    static func hint(for priority: PlanningPriority) -> TransportPriority {
        switch priority {
        case .interactive: .awaited
        case .playback: .ahead
        case .download: .background
        }
    }
}
