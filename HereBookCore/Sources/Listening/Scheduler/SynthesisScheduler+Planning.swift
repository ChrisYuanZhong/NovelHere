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
    static let audioBytesPerSecond = 6000
    /// Provisional sentence offsets of an arriving response are refreshed after this many
    /// new bytes: one second of audio.
    static let offsetRefreshBytes = audioBytesPerSecond
    /// A voice's own seconds per character are used once its complete pieces hold this
    /// many characters; the seed before.
    static let measuredCharactersBeforeUse = 200
    static let secondsPerCharacterRange = 0.1...0.4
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
    }

    private enum Acted {
        case sent(UInt64)
        case stopped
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

    private func planRound() async {
        gateWakeAt = nil
        limiterRetryAt = nil
        selectActiveConfig()
        noteVoiceOrder()
        guard let bookID = demand.bookID, !forgottenBooks.contains(bookID), demand.activity.wantsAudio else { return }
        await checkHeldStore(bookID: bookID)
        for _ in 0..<SchedulerTuning.textsPerRound {
            guard var chain = await loadChain(bookID: bookID) else { return }
            if await announce(chain) {
                // Announcing waited: decide only on what is still current.
                guard let fresh = await loadChain(bookID: bookID) else { return }
                chain = fresh
            }
            if let active = activeConfigID.flatMap(roster.usable), let pass = pass(for: active, handedOn: false, chain: chain) {
                publishBuffer(pass.bufferLevel(maxAheadSeconds: gate.lowerConfigCap(for: active.id)?.aheadSeconds))
            }
            guard mayPlan() else { return }
            switch act(on: chain) {
            case .sent(let id): await finishSending(id)
            case .stopped: return
            }
        }
    }

    /// Whether anything may be planned now: playback wants audio from the cloud, a config
    /// can take it, the store can take it, and the seek debounce is over.
    private func mayPlan() -> Bool {
        guard demand.voice != .onDevice, activeConfigID != nil || !probeCandidates().isEmpty else { return false }
        if storeBlockedUntil != nil { return false }
        return debouncer.mayRequest(now: now)
    }

    // MARK: - Deciding and acting (synchronous)

    /// Asks the configs in turn (higher ones that wait for a probe, the one in use, those
    /// ranges are handed on to) and acts on the first answer that is not "nothing".
    private func act(on chain: [LoadedChapter]) -> Acted {
        let now = self.now
        for pass in passes(for: chain) {
            switch pass.decide(gate: gate, now: now, report: latestReport) {
            case .nothing(let wakeAt):
                if let wakeAt { gateWakeAt = min(gateWakeAt ?? wakeAt, wakeAt) }
            case .check(let permit):
                startCheck(permit)
                return .stopped
            case .text(let plan):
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
                view: view, voiceIndex: voiceIndex, excluded: Array(excluded.ranges), inFlight: Array(view.inFlight.ranges))
        }
        guard !handedOn || anyHandedOn else { return nil }
        let own = flights.values.filter { $0.config.id == config.id }
        return PlanningPass(
            config: config, planner: planner(for: config), handoff: HandoffPlanner(requestSize: config.config.requestSize),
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
            lastCheckRoundTrip: lastCheckRoundTrip, passedHandoff: passedHandoff())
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
        dependencies.provider.synthesize(request, to: receiver)
        _ = debouncer.start(now: now)
        if let handoff = plan.handoff { handoffTarget = (plan.chapter.chapter, handoff) }
        return lastFlightID
    }

    /// The reservation, then the request's pump: its events are handled from now on.
    private func finishSending(_ id: UInt64) async {
        guard let flight = flights[id] else { return }
        let reservation = await flight.keys.ledger.reserve(billable: flight.token.counted)
        flights[id]?.reservation = reservation
        startPump(id)
    }

    // MARK: - Planners

    func secondsPerCharacter(for fingerprint: VoiceFingerprint) -> Double {
        guard let measured = measuredAudio[fingerprint],
              measured.characters >= SchedulerTuning.measuredCharactersBeforeUse else {
            return AudioLengthModel.seed.perCharacter
        }
        let speech = measured.seconds - Double(measured.pieces) * AudioLengthModel.seed.perRequest
        let range = SchedulerTuning.secondsPerCharacterRange
        return min(max(speech / Double(measured.characters), range.lowerBound), range.upperBound)
    }

    func policy(for fingerprint: VoiceFingerprint) -> BufferPolicy {
        BufferPolicy(
            settings: settings.buffer, speed: PlaybackRate.clamped(demand.rate),
            secondsPerCharacter: secondsPerCharacter(for: fingerprint), isLowDataMode: latestReport?.isConstrained ?? false)
    }

    private func planner(for config: ConfigRoster.Usable) -> AheadPlanner {
        AheadPlanner(
            policy: policy(for: config.fingerprint), requestSize: config.config.requestSize,
            audio: AudioLengthModel(perCharacter: secondsPerCharacter(for: config.fingerprint)))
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
        for voice in voices where audio[voice.fingerprint] == nil {
            guard let voiceAudio = await voiceAudio(key, fingerprint: voice.fingerprint, sentences: sentences) else {
                return nil
            }
            audio[voice.fingerprint] = voiceAudio
            let open = await dependencies.audioStore.unsettledSentenceRanges(
                bookID: key.bookID, chapterIndex: key.chapterIndex, fingerprint: voice.fingerprint, sentences: sentences)
            for range in open { unsettled.insert(contentsOf: range) }
        }
        return LoadedChapter(key: key, sentences: sentences, audio: audio, unsettled: unsettled)
    }

    /// The view the decision and `ChapterAudio` read: what was loaded, with the requests in
    /// flight as they are now.
    func view(of loaded: LoadedChapter, voices: [ConfigRoster.Usable]) -> ChapterView {
        var inFlight = loaded.unsettled
        for flight in flights.values where flight.chapter == loaded.key {
            inFlight.insert(contentsOf: flight.piece.sentenceRange)
        }
        return ChapterView(
            chapter: loaded.key, sentences: loaded.sentences,
            voices: voices.compactMap { voice in
                loaded.audio[voice.fingerprint].map {
                    ChapterView.Voice(
                        configID: voice.id, fingerprint: voice.fingerprint, coverage: $0.coverage, excluded: $0.excluded)
                }
            },
            inFlight: inFlight, nothingToSay: plans.nothingToSay[loaded.key] ?? RangeSet(),
            isLocalOnly: demand.voice == .onDevice || activeConfigID == nil)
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
