import AudioCodec
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSConfig
import TTSControl
import TTSPlanning

// One request's events, from the head of its response to its settlement with the gate,
// the limiter and the ledger. The pump of a request is not tied to the demand: a seek, a
// pause or a closed book never cancels it, so every byte paid for reaches its sink.
extension SynthesisScheduler {
    /// How a response ended for the store and for the gate.
    private struct Ending {
        var result: TextResult
        /// The piece as stored, whole or salvaged.
        var stored: StoredPiece?
        /// Counted characters of the sentences kept when the store failed
        /// (`StoreLoss.storeFailed`): the ledger books the request by them, not by the
        /// gate's settlement of a response the network delivered.
        var keptCounted: Int?
        /// The analysis of the response as stored whole: the voice's pace is measured on it.
        var wholeAudio: AnalyzedAudio?
        /// TTS characters of what was stored (`stored`): the whole piece, or the salvaged
        /// sentences. A download's progress counts them (`DownloadEvent.stored`).
        var storedCharacters = 0
        /// The decoder's figures when it judged the audio cut, for the request's log line.
        var audioCut: AudioCutDiagnostic?
    }

    func startPump(_ id: UInt64) {
        guard let queue = flights[id]?.receiver.queue else { return }
        Task {
            while let event = try? await queue.next() {
                await self.handle(event, flight: id)
                self.work.end()
            }
        }
    }

    private func handle(_ event: SynthesisEvent, flight id: UInt64) async {
        switch event {
        case .responseStarted(let head): await responseStarted(head, flight: id)
        case .bytes(let data): await bytesArrived(data, flight: id)
        case .finished(let completion): await finished(completion, flight: id)
        }
    }

    // MARK: - Arriving

    /// A 2xx audio answer gets its sink and its analyzer now; playback may read it while
    /// it arrives (rule 5). A sink that cannot be opened is a `StoreLoss`, not the end of
    /// this request.
    private func responseStarted(_ head: ResponseHead, flight id: UInt64) async {
        guard let flight = flights[id] else { return }
        gate.noteBytesReceived(flight.token, now: now)
        flights[id]?.head = head
        recordTrace(.responseStarted, flight: id)
        guard (200..<300).contains(head.status), head.isAudio else { return }
        do {
            let sink = try await dependencies.audioStore.openSink(for: flight.plannedPiece)
            let analyzer = PieceAnalyzer(
                bytes: sink.bytes, sentences: AlignmentSentence.spoken(in: flight.piece, of: flight.sentences),
                secondsPerCharacter: flight.secondsPerCharacter, speed: flight.speed)
            flights[id]?.sink = sink
            flights[id]?.analyzer = analyzer
            flights[id]?.analysis = Task { try await analyzer.analyze() }
            if publishesAudio(of: flight) { await publishAudio(flight.chapter) }
        } catch {
            storeLost(storeLoss(after: error, in: flight.chapter), flight: id)
        }
    }

    private func bytesArrived(_ data: Data, flight id: UInt64) async {
        guard let flight = flights[id] else { return }
        gate.noteBytesReceived(flight.token, now: now)
        flights[id]?.bytesReceived += data.count
        if !data.isEmpty, flight.isArriving { recordTrace(.firstAudioByte, flight: id) }
        guard let sink = flight.sink, flight.storeLoss == nil else { return }
        do {
            try await sink.append(data)
        } catch {
            storeLost(storeLoss(after: error, in: flight.chapter), flight: id)
            if publishesAudio(of: flight) { await publishAudio(flight.chapter) }
            return
        }
        flights[id]?.bytesSinceOffsets += data.count
        await refreshArriving(id)
    }

    /// Refreshes an arriving response's provisional offsets and tells playback, once a
    /// second of its audio has arrived since the last refresh, and at most every
    /// `SchedulerTuning.arrivingRefreshSeconds`: a refresh held back by that is due then
    /// (`refreshDueArrivals`). Nothing for a response playback does not hear of.
    private func refreshArriving(_ id: UInt64) async {
        guard let flight = flights[id], flight.isArriving, let analyzer = flight.analyzer, publishesAudio(of: flight),
              flight.bytesSinceOffsets >= flight.bytesPerSecond else { return }
        let now = self.now
        if let last = flight.offsetsRefreshedAt, now - last < SchedulerTuning.arrivingRefreshSeconds {
            guard flight.offsetsDueAt == nil else { return }
            flights[id]?.offsetsDueAt = last + SchedulerTuning.arrivingRefreshSeconds
            armTimer()
            return
        }
        flights[id]?.bytesSinceOffsets = 0
        flights[id]?.offsetsRefreshedAt = now
        let offsets = await analyzer.provisionalOffsets()
        flights[id]?.provisionalOffsets = offsets
        await publishAudio(flight.chapter)
    }

    /// The refreshes of arriving responses that `refreshArriving` held back and that are
    /// due now.
    func refreshDueArrivals() async {
        let now = self.now
        for id in flights.keys.sorted() where (flights[id]?.offsetsDueAt ?? .infinity) <= now {
            flights[id]?.offsetsDueAt = nil
            await refreshArriving(id)
        }
    }

    /// Playback hears of a request's audio while it arrives and when it settles, unless it
    /// is a download's in a book playback is not in.
    private func publishesAudio(of flight: RequestFlight) -> Bool {
        flight.downloadID == nil || flight.chapter.bookID == demand.bookID
    }

    /// The store did not take the response: it is received to its end all the same and
    /// settled by the transport (`end`). A store that failed holds new text; a refusal for
    /// a deleted book does not, since nothing is wrong with the store.
    private func storeLost(_ loss: StoreLoss, flight id: UInt64) {
        guard flights[id] != nil, flights[id]?.storeLoss == nil else { return }
        flights[id]?.storeLoss = loss
        if loss == .storeFailed { holdStore() }
    }

    /// A refusal for a book `forgetBook` named is the deletion's (`AudioStore.removeBook`
    /// took the piece's sinks and rows, then the book's row went, so a sink cannot even be
    /// opened); `PieceWriteError.closed` and `PieceReadError.removed` say the same of any
    /// book. Everything else is the store's own failure.
    private func storeLoss(after error: any Error, in chapter: ChapterKey) -> StoreLoss {
        if forgottenBooks.contains(chapter.bookID) || (error as? PieceWriteError) == .closed
            || (error as? PieceReadError) == .removed {
            return .bookRemoved
        }
        return .storeFailed
    }

    // MARK: - Settling

    private func finished(_ completion: SynthesisCompletion, flight id: UInt64) async {
        guard let sealing = flights[id] else { return }
        if let sink = sealing.sink { await sink.seal() }
        var analysis: AnalyzedAudio?
        do {
            analysis = try await sealing.analysis?.value
        } catch let error as PieceReadError {
            // The bytes went away under the analysis: the store's doing, not the network's.
            storeLost(storeLoss(after: error, in: sealing.chapter), flight: id)
        } catch {
            // Not decodable to its end: judged as audio that was cut (`end`).
        }
        guard let flight = flights[id] else { return }
        let ending = await end(flight, completion: completion, analysis: analysis)
        if let firstByte = completion.timing.firstByteSeconds, flight.sink != nil {
            noteFirstByte(firstByte, configID: flight.config.id)
        }

        switch completion.localFailure {
        case .secretStoreUnavailable: heldForSecrets.insert(flight.config.id)
        case .nothingToSay: plans.addNothingToSay(flight.piece.sentenceRange, in: flight.chapter)
        case .configUnusable, .sessionRetired, .spendGuard, nil: break
        }

        let settledAt = now
        let healthBefore = gate.health(for: flight.config.id)?.state
        var settlement = gate.finishText(
            flight.token, result: ending.result, limiterUsage: flight.keys.limiter.usage(), now: settledAt)
        if let kept = ending.keptCounted, let reserved = settlement?.usage.reserved {
            settlement?.usage.received = min(kept, reserved)
            settlement?.usage.lost = reserved - min(kept, reserved)
        }
        flight.slot.settle(refund: settlement?.refundLimiterSlot ?? false)
        if settlement?.wasRateLimited == true {
            flight.keys.limiter.noteRateLimited()
            // The 429 evidence survives a relaunch (design-3 §6.4).
            saveLinkMemory()
        }
        if settlement?.followUp == .resanitizeThenHandOn { await noteRejection(flight) }
        if gate.health(for: flight.config.id)?.state != healthBefore, sentWithOldCredentials(flight) {
            restartAfterEdit(flight.config.id)
        }

        flights[id] = nil
        audioChanged(in: flight.chapter)

        if let reservation = flight.reservation {
            // What a failed store did not keep is not the link's loss (`keptCounted` is set
            // exactly then): it stays out of the record rule 6 reads after a restart.
            _ = await flight.keys.ledger.settle(
                reservation, received: settlement?.usage.received ?? 0, lost: settlement?.usage.lost ?? 0,
                recordsLoss: ending.keptCounted == nil)
        }
        if let settlement {
            dependencies.diagnostics.record(.request(RequestDiagnostic(
                configID: flight.config.id, session: SessionKey(host: flight.token.host, session: flight.token.session),
                purpose: flight.purpose, characters: flight.piece.characterCount, completion: completion,
                settlement: settlement, audioCut: ending.audioCut)))
            let delivered = settlement.outcome == .complete || settlement.outcome == .cutAudio
            let cleanSuccess = delivered && ending.result.deliveredFasterThanPlayback
            if settlement.usage.lost > 0 || cleanSuccess { saveLinkMemory() }
        }
        if ending.result.outcome == .complete || ending.result.outcome == .cutAudio {
            // A cut answer has no whole audio to measure the pace on (`wholeAudio` is nil),
            // but it says the config works.
            await noteSuccess(flight, analysis: ending.wholeAudio)
        }
        if ending.stored != nil { await applyRetentionIfDue() }
        if publishesAudio(of: flight) { await publishAudio(flight.chapter) }
        await downloadFlightSettled(flight, stored: ending.stored, storedCharacters: ending.storedCharacters)
        await runPass()
    }

    /// Ends the sink the way the audio and the transport say (PLAN 6.7 "What an attempt
    /// costs") and makes the result for the gate.
    private func end(_ flight: RequestFlight, completion: SynthesisCompletion, analysis: AnalyzedAudio?) async -> Ending {
        let status = completion.report.httpStatus ?? 0
        // The audio's verdict counts for a 2xx audio answer the transport saw complete, and
        // only when the store followed it to its end: what the store did not take says
        // nothing about the network.
        let transportComplete = flight.sink != nil && (200..<300).contains(status)
            && completion.report.urlErrorCode == nil && !completion.report.canceledByUs
        let judgesAudio = transportComplete && flight.storeLoss == nil
        // Audio at a server rate above 1x ends in a shorter silence (`verdict(speed:)`).
        let verdict: ReceivedAudioVerdict = judgesAudio ? (analysis?.verdict(speed: flight.speed) ?? .cut) : .whole
        // Decision 78: every cut verdict says why in the request's log line.
        let audioCut = verdict == .cut ? AudioCutDiagnostic(
            audioSeconds: analysis?.duration, closingSilenceSeconds: analysis?.trailingSilence,
            neededSilenceSeconds: AnalyzedAudio.minimumTrailingSilence(speed: flight.speed),
            endUndecodable: analysis.map { $0.decodeError != nil } ?? true) : nil
        let outcome = completion.outcome(audio: verdict)
        switch outcome {
        case .complete:
            guard flight.storeLoss == nil, let sink = flight.sink, let analysis else {
                return await endLocally(flight, completion: completion, analysis: analysis)
            }
            // The audio is made at the listening speed: its seconds are listening seconds.
            let result = TextResult.complete(fasterThanPlayback: completion.timing.deliveredFasterThanPlayback(
                audioSeconds: analysis.duration, rate: PlaybackRate.normal))
            do {
                let stored = try await finishSink(sink, timing: analysis.wholeTiming())
                return Ending(
                    result: result, stored: stored, wholeAudio: analysis, storedCharacters: flight.piece.characterCount)
            } catch PieceWriteError.closed {
                // The book is gone: the store has removed everything already.
                return Ending(result: result, wholeAudio: analysis)
            } catch {
                // `invalidSalvage`, `io`, or an index that refused twice: the store failed.
                holdStore()
                var failed = flight
                failed.storeLoss = .storeFailed
                return await endLocally(failed, completion: completion, analysis: analysis)
            }
        case .startedThenDropped:
            var ending = await salvage(flight, analysis: analysis)
            ending.audioCut = audioCut
            return ending
        case .cutAudio:
            return await keepWhatTheAudioConfirms(flight, completion: completion, analysis: analysis, audioCut: audioCut)
        case .silentAudio:
            if let sink = flight.sink, await !endSink(sink, .unusable, in: flight.chapter) {
                plans.addUnrecordedExclusion(flight.piece.sentenceRange, in: flight.chapter, fingerprint: flight.config.fingerprint)
            }
            return Ending(result: .silentAudio)
        case .neverSent, .notFullySent, .httpStatus, .possiblySent:
            if let sink = flight.sink { await endSink(sink, .discarded, in: flight.chapter) }
            return Ending(result: TextResult(
                outcome: outcome, hints: completion.hints,
                canceledBecauseNetworkWentAway: flight.canceledBecauseNetworkWentAway))
        }
    }

    /// A response the network delivered whole that the store did not take whole
    /// (`StoreLoss`): the gate is told it completed, at the pace its length predicts. A
    /// failed store keeps what reached it up to the last sure sentence end, and the
    /// ledger books those sentences as received and the rest as lost; for a deleted book
    /// the store has removed everything already.
    private func endLocally(_ flight: RequestFlight, completion: SynthesisCompletion, analysis: AnalyzedAudio?) async -> Ending {
        let audioSeconds = Double(flight.piece.characterCount) * flight.secondsPerCharacter
        let result = TextResult.complete(fasterThanPlayback: completion.timing.deliveredFasterThanPlayback(
            audioSeconds: audioSeconds, rate: PlaybackRate.normal))
        guard flight.storeLoss == .storeFailed else { return Ending(result: result) }
        let kept = await keepConfirmedPart(of: flight, analysis: analysis)
        return Ending(result: result, stored: kept.stored, keptCounted: kept.counted, storedCharacters: kept.characters)
    }

    /// `finish`, repeated once when the index refused (the call may be repeated).
    private func finishSink(_ sink: any PieceSink, timing: PieceTiming) async throws -> StoredPiece {
        do {
            return try await sink.finish(timing)
        } catch PieceWriteError.index {
            return try await sink.finish(timing)
        }
    }

    /// How `endSink` ends a sink.
    enum SinkEnding {
        /// `fail(keeping: nil)`: nothing is kept.
        case discarded
        /// `failAsUnusable`: nothing is kept, and the voice is not asked for the range again.
        case unusable
    }

    /// Ends a sink with nothing kept, repeated once when the index refused (the call may be
    /// repeated). True when it ended so. A sink the store still refuses to end stays open in
    /// the store, its range on its way for every planner: it is ended with nothing kept
    /// before a store check may end the hold (`checkHeldStore`), and the store is held
    /// until then.
    @discardableResult
    func endSink(_ sink: any PieceSink, _ ending: SinkEnding, in chapter: ChapterKey) async -> Bool {
        for attempt in 1...2 {
            do {
                switch ending {
                case .discarded: _ = try await sink.fail(keeping: nil)
                case .unusable: try await sink.failAsUnusable()
                }
                return true
            } catch PieceWriteError.index {
                guard attempt == 2 else { continue }
                unendedSinks.append(UnendedSink(sink: sink, chapter: chapter))
                holdStore()
            } catch {
                // `closed`: the sink has ended, or its book is gone.
                return false
            }
        }
        return false
    }

    /// Decision 78: the whole answer arrived and its audio ends cut. What the audio confirms
    /// is kept as after a drop (rule 5); for the link it is a delivered response
    /// (`TextResult.cutAudio`), so the sentences after the kept part go into the next piece
    /// of normal size. The sentence the audio stops confirming in has one cut verdict more
    /// (`CutSentences`; the ones after it, which the audio may never have reached, none). At
    /// its second it is not asked of this voice again in this process: the next voice, else
    /// the on-device voice, reads it, as after a silent 200.
    private func keepWhatTheAudioConfirms(
        _ flight: RequestFlight, completion: SynthesisCompletion, analysis: AnalyzedAudio?, audioCut: AudioCutDiagnostic?
    ) async -> Ending {
        let kept = await keepConfirmedPart(of: flight, analysis: analysis)
        if let cut = CutSentences.cutSentence(in: flight.piece.sentenceRange, keptEnd: kept.end, sentences: flight.sentences),
           cutSentences.record(cut, in: flight.chapter, sentences: flight.sentences, fingerprint: flight.config.fingerprint) {
            plans.addUnrecordedExclusion(cut..<cut + 1, in: flight.chapter, fingerprint: flight.config.fingerprint)
        }
        let audioSeconds = analysis?.duration ?? Double(flight.piece.characterCount) * flight.secondsPerCharacter
        let result = TextResult.cutAudio(fasterThanPlayback: completion.timing.deliveredFasterThanPlayback(
            audioSeconds: audioSeconds, rate: PlaybackRate.normal))
        return Ending(result: result, stored: kept.stored, storedCharacters: kept.characters, audioCut: audioCut)
    }

    /// Rule 5 after a cut: the received part is kept up to its last sure sentence end, and
    /// only the sentences after it become a hole again.
    private func salvage(_ flight: RequestFlight, analysis: AnalyzedAudio?) async -> Ending {
        let kept = await keepConfirmedPart(of: flight, analysis: analysis)
        let estimate = analysis.map { min(Int($0.duration / flight.secondsPerCharacter), flight.piece.characterCount) } ?? 0
        return Ending(
            result: .dropped(
                keptCounted: kept.counted, deliveredCharacters: kept.stored == nil ? estimate : kept.characters,
                canceledBecauseNetworkWentAway: flight.canceledBecauseNetworkWentAway),
            stored: kept.stored, storedCharacters: kept.characters)
    }

    /// Ends the sink with the sentences up to the last sure sentence end of the bytes that
    /// reached it (`fail(keeping:)`), or with nothing. Counted and display characters of
    /// what was stored, and the end of its sentence range (nil when nothing was stored).
    private func keepConfirmedPart(
        of flight: RequestFlight, analysis: AnalyzedAudio?
    ) async -> (stored: StoredPiece?, counted: Int, characters: Int, end: Int?) {
        guard let sink = flight.sink else { return (nil, 0, 0, nil) }
        let cut = analysis?.salvage()
        let planner = PiecePlanner(
            sentences: flight.sentences, requestSize: flight.config.config.requestSize,
            secondsPerCharacter: flight.secondsPerCharacter)
        let salvage = planner.salvage(flight.piece, lastConfirmedEntry: cut?.lastConfirmedEntry)
        let kept = salvage.kept.flatMap { kept in
            cut.map { SalvagedAudio(kept: kept, byteCount: $0.byteCount, timing: $0.timing) }
        }
        let stored: StoredPiece?
        do {
            stored = try await sink.fail(keeping: kept)
        } catch {
            await endSink(sink, .discarded, in: flight.chapter)
            stored = nil
        }
        guard stored != nil else { return (nil, 0, 0, nil) }
        return (
            stored, salvage.keptBillable { BillableCounter.count(text: $0, config: flight.config.azure) },
            salvage.kept?.characterCount ?? 0, salvage.kept?.sentenceRange.upperBound)
    }

    /// A 400 / 415: re-sanitized and retried once (the range is a hole again), then handed
    /// on to the next config for good (`PieceErrorPolicy`).
    private func noteRejection(_ flight: RequestFlight) async {
        let key = RejectionKey(
            chapter: flight.chapter, fingerprint: flight.config.fingerprint, sentenceRange: flight.piece.sentenceRange)
        rejections[key, default: 0] += 1
        guard PieceErrorPolicy.decision(rejections: rejections[key] ?? 1) == .handToNextConfig else { return }
        do {
            try await dependencies.audioStore.recordUnusable(flight.plannedPiece)
        } catch {
            plans.addUnrecordedExclusion(flight.piece.sentenceRange, in: flight.chapter, fingerprint: flight.config.fingerprint)
        }
    }

    /// A complete audible response: the config's first success is recorded, and the
    /// voice's pace measured.
    private func noteSuccess(_ flight: RequestFlight, analysis: AnalyzedAudio?) async {
        if let analysis {
            var measured = measuredAudio[flight.config.fingerprint] ?? MeasuredAudio()
            measured.seconds += analysis.duration
            measured.characters += flight.piece.characterCount
            measured.pieces += 1
            measuredAudio[flight.config.fingerprint] = measured
        }
        let config = flight.config.config
        guard !config.hasSucceededBefore, succeededConfigs.insert(config.id).inserted else { return }
        await dependencies.configSuccess.markSucceeded(configID: config.id)
    }

    /// The key or the host of the request's config was edited while it was in flight, so
    /// its answer is about the old credentials.
    private func sentWithOldCredentials(_ flight: RequestFlight) -> Bool {
        guard let current = roster.usable(flight.config.id) else { return false }
        return current.keyFingerprint != flight.config.keyFingerprint || current.host != flight.config.host
    }

    /// An answer to the old credentials moved the config's own state (a late 401, 403 or
    /// 429): the config starts over as it did at the edit (`CloudGate.register` with
    /// `credentialsChanged`, a check owed), since PLAN 6.7 tries a config again "after the
    /// config is edited", and the edit came first.
    private func restartAfterEdit(_ id: String) {
        guard let config = roster.usable(id) else { return }
        gate.register(
            config.id, host: config.host, tier: config.config.tier, hasSucceededBefore: config.config.hasSucceededBefore,
            isEnabled: true, credentialsChanged: true, healthConfiguration: dependencies.healthConfiguration)
    }

    /// PLAN 6.6: each host's loss gap level and size ceiling survive a restart, and so do
    /// each config's 429 run and quota state (design-3 §6.4).
    func saveLinkMemory() {
        try? dependencies.linkMemory.saveLinkMemory(SavedLinkMemory(
            savedAt: dependencies.dates.now(), links: gate.linkMemory(now: now), configs: gate.configHealthMemory(now: now)))
    }
}
