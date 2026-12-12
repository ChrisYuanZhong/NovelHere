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
        /// The piece as stored: only ever whole.
        var stored: StoredPiece?
        /// The store failed (`StoreLoss.storeFailed`) and kept nothing of a response the
        /// network delivered: the ledger books the request as lost, not by the gate's
        /// settlement, and not as the link's loss.
        var storeFailed = false
        /// The analysis of the response as stored whole: the voice's pace is measured on it.
        var wholeAudio: AnalyzedAudio?
        /// TTS characters of what was stored (`stored`): the whole piece. A download's
        /// progress counts them (`DownloadEvent.stored`).
        var storedCharacters = 0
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
            let loss = storeLoss(after: error, in: flight.chapter)
            storeLost(loss, flight: id)
            // A reader can only have what reached the file: it learns at once that the
            // response will not be whole, while the network may still be delivering it.
            if loss == .storeFailed { await endSink(sink, in: flight.chapter) }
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
        guard let settling = flights[id] else { return }
        // Decision 81: a transfer that ended clean ended where the sender ended it, so its
        // bytes have ended. One that broke keeps nothing: its readers read every byte that
        // arrived and then learn that it broke (`PieceSink.fail`), never an end that would
        // pass for a whole answer. A sink of a store loss has ended already.
        if let sink = settling.sink, settling.storeLoss == nil {
            if completion.report.transferBroke {
                flights[id]?.transferBroke = true
                await endSink(sink, in: settling.chapter)
            } else {
                await sink.seal()
            }
        }
        var analysis: AnalyzedAudio?
        do {
            analysis = try await settling.analysis?.value
        } catch let error as PieceReadError {
            // The bytes went away under the analysis: the store's doing, not the network's.
            storeLost(storeLoss(after: error, in: settling.chapter), flight: id)
        } catch {
            // Only a cancel of the analysis comes here (undecodable bytes are part of its
            // result): `end` keeps nothing of a piece it cannot time.
        }
        guard let flight = flights[id] else { return }
        let ending = await end(flight, completion: completion, analysis: analysis)
        if let firstByte = completion.timing.firstByteSeconds, flight.sink != nil {
            noteFirstByte(firstByte, configID: flight.config.id)
        }

        switch completion.localFailure {
        case .secretStoreUnavailable: heldForSecrets.insert(flight.config.id)
        case .nothingToSay:
            if indicesHold(flight) { plans.addNothingToSay(flight.piece.sentenceRange, in: flight.chapter) }
        case .configUnusable, .sessionRetired, .spendGuard, nil: break
        }

        let settledAt = now
        let healthBefore = gate.health(for: flight.config.id)?.state
        var settlement = gate.finishText(
            flight.token, result: ending.result, limiterUsage: flight.keys.limiter.usage(),
            repeatsPieceError: repeatsPieceError(flight), now: settledAt)
        if ending.storeFailed, let reserved = settlement?.usage.reserved {
            settlement?.usage.received = 0
            settlement?.usage.lost = reserved
        }
        flight.slot.settle(refund: settlement?.refundLimiterSlot ?? false)
        if settlement?.wasRateLimited == true {
            flight.keys.limiter.noteRateLimited()
            // The 429 evidence survives a relaunch (design-3 §6.4).
            saveLinkMemory()
        }
        if settlement?.followUp == .retryOnceThenOnDeviceVoice { noteRejection(flight) }
        if gate.health(for: flight.config.id)?.state != healthBefore, sentWithOldCredentials(flight) {
            restartAfterEdit(flight.config.id)
        }

        flights[id] = nil
        audioChanged(in: flight.chapter)

        if let reservation = flight.reservation {
            // What a failed store did not keep is not the link's loss: it stays out of the
            // record rule 6 reads after a restart.
            _ = await flight.keys.ledger.settle(
                reservation, received: settlement?.usage.received ?? 0, lost: settlement?.usage.lost ?? 0,
                recordsLoss: !ending.storeFailed)
        }
        if let settlement {
            dependencies.diagnostics.record(.request(RequestDiagnostic(
                configID: flight.config.id, session: SessionKey(host: flight.token.host, session: flight.token.session),
                purpose: flight.purpose, characters: flight.piece.characterCount, completion: completion,
                settlement: settlement, audio: Self.audioDiagnostic(flight, completion: completion, analysis: analysis))))
            let cleanSuccess = settlement.outcome == .complete && ending.result.deliveredFasterThanPlayback
            if settlement.usage.lost > 0 || cleanSuccess { saveLinkMemory() }
        }
        if ending.result.outcome == .complete {
            // An answer the store did not take whole has no whole audio to measure the pace
            // on (`wholeAudio` is nil), but it says the config works.
            await noteSuccess(flight, analysis: ending.wholeAudio, seconds: completion.timing.totalSeconds)
        }
        if ending.stored != nil { await applyRetentionIfDue() }
        if publishesAudio(of: flight) { await publishAudio(flight.chapter) }
        await downloadFlightSettled(flight, stored: ending.stored, storedCharacters: ending.storedCharacters)
        await runPass()
    }

    /// Decision 81: whether the answer is whole is the transfer's end, never a measurement
    /// of its sound. A 2xx audio answer whose transfer ended without an error is whole: its
    /// bytes are stored and played in full when they are valid audio (`AnalyzedAudio.check`,
    /// a fact of their format), whatever they sound like; when they are not, it is the
    /// provider's error and nothing is kept. One that ended with an error keeps nothing and
    /// is asked for again (`dropped`). The sentence aligner only times the sentences.
    private func end(_ flight: RequestFlight, completion: SynthesisCompletion, analysis: AnalyzedAudio?) async -> Ending {
        let status = completion.report.httpStatus ?? 0
        // The format check counts for a 2xx audio answer whose transfer ended clean, and only
        // when the store followed its bytes to their end: what the store did not take says
        // nothing about the provider. Without an analysis (a cancel of it) there is nothing
        // that could be stored: it is ended locally, keeping nothing.
        let endedClean = flight.sink != nil && (200..<300).contains(status) && !completion.report.transferBroke
        let check: ReceivedAudioCheck = endedClean && flight.storeLoss == nil ? analysis?.check ?? .valid : .valid
        let outcome = completion.outcome(audio: check)
        switch outcome {
        case .complete:
            guard flight.storeLoss == nil, let sink = flight.sink, let analysis else {
                return await endLocally(flight, completion: completion)
            }
            // The audio is made at the listening speed: its seconds are listening seconds.
            let result = TextResult.complete(
                fasterThanPlayback: completion.timing.deliveredFasterThanPlayback(audioSeconds: analysis.duration))
            do {
                let stored = try await sink.finish(analysis.wholeTiming())
                return Ending(
                    result: result, stored: stored, wholeAudio: analysis, storedCharacters: flight.piece.characterCount)
            } catch PieceWriteError.closed {
                // The book is gone: the store has removed everything already.
                return Ending(result: result, wholeAudio: analysis)
            } catch {
                // `notWhole`, `io`, or an index that refused: the store failed. Asked once:
                // a locked database was waited out by its busy timeout already, and a full
                // disk or a damaged index is still there a moment later. The sink is ended
                // with nothing kept, or held for the store check (`endSink`).
                holdStore()
                var failed = flight
                failed.storeLoss = .storeFailed
                return await endLocally(failed, completion: completion)
            }
        case .startedThenDropped:
            return dropped(flight, analysis: analysis)
        case .invalidAudio, .neverSent, .notFullySent, .httpStatus, .possiblySent:
            if let sink = flight.sink { await endSink(sink, in: flight.chapter) }
            return Ending(result: TextResult(
                outcome: outcome, hints: completion.hints,
                canceledBecauseNetworkWentAway: flight.canceledBecauseNetworkWentAway))
        }
    }

    /// What arrived of a 2xx audio answer that the store followed, for the request's log
    /// line: how its transfer ended, its frames, their length, the format check.
    private static func audioDiagnostic(
        _ flight: RequestFlight, completion: SynthesisCompletion, analysis: AnalyzedAudio?
    ) -> ReceivedAudioDiagnostic? {
        guard flight.sink != nil, let analysis else { return nil }
        return ReceivedAudioDiagnostic(
            transferEnd: completion.report.transferBroke ? .broken : .clean, check: analysis.check, frames: analysis.frames.frameCount,
            audioSeconds: analysis.duration, strayBytes: analysis.strayByteCount)
    }

    /// A response the network delivered whole that the store did not take whole
    /// (`StoreLoss`): the gate is told it completed, at the pace its length predicts. A
    /// failed store keeps nothing of it (what reached it may stop inside a sentence), and
    /// the ledger books the request as lost; for a deleted book the store has removed
    /// everything already. Without either (the analysis was canceled) the sink is ended
    /// with nothing kept.
    private func endLocally(_ flight: RequestFlight, completion: SynthesisCompletion) async -> Ending {
        let audioSeconds = Double(flight.piece.characterCount) * flight.secondsPerCharacter
        let result = TextResult.complete(
            fasterThanPlayback: completion.timing.deliveredFasterThanPlayback(audioSeconds: audioSeconds))
        if flight.storeLoss != .bookRemoved, let sink = flight.sink { await endSink(sink, in: flight.chapter) }
        return Ending(result: result, storeFailed: flight.storeLoss == .storeFailed)
    }

    /// Ends a sink with nothing kept (`PieceSink.fail`): its readers read every byte that
    /// arrived and then learn that it is not a whole response. A sink the store refuses to
    /// end (the index refused) stays open in the store, its range on its way for every
    /// planner: it is ended before a store check may end the hold (`checkHeldStore`), and
    /// the store is held until then. True when it ended so. Ending a sink that has ended
    /// does nothing (a store failure ends it while the response arrives, and `endLocally`
    /// asks again).
    @discardableResult
    func endSink(_ sink: any PieceSink, in chapter: ChapterKey) async -> Bool {
        do {
            try await sink.fail()
            return true
        } catch PieceWriteError.index {
            if !unendedSinks.contains(where: { $0.sink.pieceID == sink.pieceID }) {
                unendedSinks.append(UnendedSink(sink: sink, chapter: chapter))
            }
            holdStore()
        } catch {
            // `closed`: the sink has ended, or its book is gone.
        }
        return false
    }

    /// Rule 5 after a broken transfer (decision 81: the transfer ended with an error):
    /// nothing of it is kept (`finished` ended its sink) and the whole piece is a hole
    /// again. Where the received audio stopped inside its text is a measurement of the
    /// sound, and a sentence kept by a wrong one would be stored short for good; buying the
    /// received part again costs only money. Playback has heard what arrived, and goes on
    /// from the sentence it was in when that ran out. The seconds that arrived size the
    /// next piece (rule 3).
    private func dropped(_ flight: RequestFlight, analysis: AnalyzedAudio?) -> Ending {
        let estimate = analysis.map { min(Int($0.duration / flight.secondsPerCharacter), flight.piece.characterCount) } ?? 0
        return Ending(result: .dropped(
            deliveredCharacters: estimate, canceledBecauseNetworkWentAway: flight.canceledBecauseNetworkWentAway))
    }

    /// A piece error (`PieceErrorPolicy`: an undocumented status, or a 200 whose body is
    /// not audio, decision 81, on a config that has worked): asked once more (the range is
    /// a hole again), then not asked of this voice again in this process, and the on-device
    /// voice reads it (`ChapterPlans.onDeviceOnly`), never the next server voice: the
    /// provider's trouble, which may pass, is neither a voice that is set up wrong nor one
    /// that said it is out of service (owner, 2026-12-08). A later launch asks the voice
    /// again. (A 400 or 415 is no piece error: the gate marks the voice's settings wrong.
    /// So does a piece error on the third piece in a row from one voice, and that answer
    /// does not come here: playback moves to the next server voice.)
    private func noteRejection(_ flight: RequestFlight) {
        // A piece planned on another split of the chapter (decision 121) is asked again as
        // the new text has it; its range of the old split is not held against this voice.
        guard indicesHold(flight) else { return }
        let key = rejectionKey(flight)
        let count = (rejections[key] ?? 0) + 1
        rejections[key] = count
        guard PieceErrorPolicy.decision(rejections: count) == .handToOnDeviceVoice else { return }
        plans.addOnDeviceOnly(flight.piece.sentenceRange, in: flight.chapter, fingerprint: flight.config.fingerprint)
    }

    /// The request asks again for a piece this voice answered with a piece error: the gate
    /// does not count its own piece error again, since the run that makes a "Voice settings
    /// error" is of pieces (owner, 2026-12-08: about three pieces in a row).
    private func repeatsPieceError(_ flight: RequestFlight) -> Bool {
        indicesHold(flight) && (rejections[rejectionKey(flight)] ?? 0) > 0
    }

    /// Whether `flight.piece.sentenceRange` still names the sentences the request was sent
    /// for, so that what its answer says about them (nothing to say, a piece error) may be
    /// recorded under those indices. Always, unless the book's shown text changed while it
    /// was in flight (decision 121); then only when the chapter's sentences are at hand and
    /// the piece's are among them unchanged (`RequestFlight.matches`). The records are per
    /// process and were dropped for the book at the change, so one not made costs at most
    /// one more request.
    private func indicesHold(_ flight: RequestFlight) -> Bool {
        guard flight.plannedBeforeTextChange else { return true }
        let key = ChapterPlans.TextKey(chapter: flight.chapter, speaksTitle: demand.speaksChapterTitles)
        guard let current = plans.sentences[key] else { return false }
        return flight.matches(current)
    }

    private func rejectionKey(_ flight: RequestFlight) -> RejectionKey {
        RejectionKey(
            chapter: flight.chapter, fingerprint: flight.config.fingerprint, sentenceRange: flight.piece.sentenceRange)
    }

    /// A whole response: the config's first success is recorded, the voice's pace measured,
    /// and the time its server took (`seconds`, from sending to the last byte).
    private func noteSuccess(_ flight: RequestFlight, analysis: AnalyzedAudio?, seconds: TimeInterval) async {
        if seconds.isFinite, seconds > 0 {
            var synthesis = measuredSynthesis[flight.config.id] ?? MeasuredSynthesis()
            synthesis.seconds += seconds
            synthesis.characters += flight.piece.characterCount
            measuredSynthesis[flight.config.id] = synthesis
        }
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
            isEnabled: true, credentialsChanged: true, healthConfiguration: dependencies.healthConfiguration, now: now)
    }

    /// PLAN 6.6: each host's loss gap level and size ceiling survive a restart, and so do
    /// each config's 429 run and quota state (design-3 §6.4).
    /// A failed save is a `.storage(.writeFailed)` line (PLAN §11); the next change saves again.
    func saveLinkMemory() {
        do {
            try dependencies.linkMemory.saveLinkMemory(SavedLinkMemory(
                savedAt: dependencies.dates.now(), links: gate.linkMemory(now: now), configs: gate.configHealthMemory(now: now)))
        } catch {
            dependencies.diagnostics.record(.storage(StorageDiagnostic(.writeFailed)))
        }
    }
}
