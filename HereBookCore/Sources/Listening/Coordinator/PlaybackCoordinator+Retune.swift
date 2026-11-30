import AudioCodec
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

/// What a retune changes (design-2 §1.4, §8.3).
enum RetuneKind: Equatable {
    /// The listening speed, to this value.
    case speed(Double)
    /// An audio-affecting edit of the cloud voice with this config.
    case voice(configID: String)
}

/// A retune while playing whose cut has not happened yet (design-2 §1.4, C4).
struct PendingRetune {
    var kind: RetuneKind
    /// The first sentence the new settings' audio is bought from: the ramp's anchor.
    var anchor: SentencePosition
    /// The anchor moved once already; it does not move again.
    var reanchored = false
    /// The items queued at the change: the bridge. Old audio plays only from these (C4);
    /// `revalidateQueue` keeps them although their voices are no longer current.
    var bridge: Set<RenderItemID>
    /// The pieces and fingerprints they play: never what a cut enters.
    var bridgePieces: Set<UUID>
    var bridgeFingerprints: Set<VoiceFingerprint>
    /// The last sentence of the ladder's first two steps (the anchor sentence and a
    /// first-size piece), by estimate: a playhead past it with no cut re-anchors once.
    var ladderEnd: SentencePosition
    /// The unit last seen playing, for `retuneBoundaryMissed`.
    var lastUnit: UnitMark?

    struct UnitMark: Equatable {
        var item: RenderItemID
        var run: Int
    }

    /// Whether audio of `layout` is the new settings' audio, which a cut may enter.
    func accepts(_ layout: PieceLayout) -> Bool {
        guard !bridgePieces.contains(layout.pieceID) else { return false }
        switch kind {
        case .speed(let rate):
            return abs(layout.speed - SpeedSupport.cloudVoice(named: layout.voiceName).speaks(at: rate)) < 0.001
        case .voice:
            return layout.fingerprint.map { !bridgeFingerprints.contains($0) } ?? true
        }
    }
}

// The lazy cut (design-2 §1.4): a speed commit or an audio-affecting voice edit while
// playing stops nothing. The old audio already queued plays on (the bridge, C4), the new
// settings' audio is bought from the first unit boundary at least `cutLeadSeconds` ahead
// with the ramp 20, first, later, and playback cuts over at the first boundary at least
// `cutMarginSeconds` ahead where the new audio can be entered. Paused, the next play starts
// the paused sentence again at the new settings (§1.6).
extension PlaybackCoordinator {
    /// Bytes of the first decode window an arriving response must have delivered before a
    /// cut may enter it (`MP3PCMSource`'s first read: 30 frames of Azure's default format).
    static let firstDecodeWindowBytes = 4_320
    /// How soon a pending cut looks again at a response whose first decode window is not
    /// in yet.
    static let retuneRecheckSeconds: TimeInterval = 0.1

    // MARK: - Commands

    func performSetRate(_ rate: Double) async {
        let new = PlaybackRate.normalized(rate)
        if new != preferences.rate {
            preferences.rate = new
            await rateChanged()
        }
        await sendDemand(force: true)
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
    }

    /// The speed in `preferences` just changed (a command or new settings).
    func rateChanged() async {
        record(.rateChanged, value: preferences.rate)
        speech.resetPace(to: localRate)
        await beginRetune(.speed(preferences.rate))
        await publishNowPlaying(force: true)
    }

    func performRetune(_ reason: RetuneReason) async {
        switch reason {
        case .voiceEdit(let configID, let revision):
            configRevision = revision
            let playing = queue.first(where: \.hasStarted)?.cloudRun?.layout.configID
            let paused = queue.first?.cloudRun?.layout.configID ?? link.activeConfigID
            if lifecycle.phase == .playing {
                if playing == configID { await beginRetune(.voice(configID: configID)) }
            } else if isPaused, paused == configID {
                retuneOnPlay = true
            }
        }
        await sendDemand(force: true)
    }

    // MARK: - The retune

    /// Playing: the lazy cut. Paused: the next play retunes. Stopped, or no book open: only
    /// the setting changed.
    func beginRetune(_ kind: RetuneKind) async {
        guard book != nil else { return }
        if lifecycle.phase == .playing {
            await retuneWhilePlaying(kind)
        } else if isPaused {
            pendingRetune = nil
            retuneOnPlay = true
        }
    }

    private func retuneWhilePlaying(_ kind: RetuneKind) async {
        guard let playingIndex = queue.firstIndex(where: \.hasStarted) else {
            await retuneAtOnce()
            return
        }
        let reading = await readPosition()
        // `readPosition` may have dropped nothing; the index still names the item playing.
        guard queue.indices.contains(playingIndex) else { return }
        let item = queue[playingIndex]
        switch item.content {
        case .local:
            // The sentence playing finishes at the old speed; everything after it is made
            // again at the new one, at once (the on-device voice renders a sentence much
            // faster than one plays).
            openTrace(.retune)
            pendingRetune = nil
            let next = sentenceAfter(itemAt: playingIndex)
            if queue.indices.contains(playingIndex + 1) {
                await truncateTail(from: playingIndex + 1, resumingAt: resumeCursor(for: queue[playingIndex + 1], at: playingIndex + 1))
            } else {
                speech.discardAhead()
            }
            ramp = .retune(anchor: next, cutDone: true)
            traceStage(.retuneAnchored)
            traceStage(.retuneCut)
            stayed.reset(now: now)
            await fillQueue()
            await afterFill()
        case .cloud(let run):
            if case .speed(let rate) = kind {
                let speaks = SpeedSupport.cloudVoice(named: run.layout.voiceName).speaks(at: rate)
                // A Fixed Speed voice, or audio already at the new speed (a release back to
                // the speed playing): nothing to cut over to.
                if abs(run.layout.speed - speaks) < 0.001, run.layout.fingerprint != nil {
                    pendingRetune = nil
                    if ramp?.isRetune == true { ramp = nil }
                    return
                }
            }
            openTrace(.retune)
            var anchor = sentenceAfter(itemAt: playingIndex)
            var lead: TimeInterval?
            if let reading, reading.reading.itemIndex == playingIndex,
               let found = Self.unitStart(in: run, after: reading.reading.runIndex, atLeast: reading.position.seconds + RetuneDefaults.cutLeadSeconds) {
                anchor = SentencePosition(chapterIndex: run.chapterIndex, sentenceIndex: found.sentence)
                lead = found.seconds - reading.position.seconds
            }
            // On-device sentences rendered ahead at the old speed are dropped and made again.
            if let firstLocal = queue.indices.first(where: { $0 > playingIndex && queue[$0].isLocal }) {
                await truncateTail(from: firstLocal, resumingAt: resumeCursor(for: queue[firstLocal], at: firstLocal))
            }
            speech.discardAhead()
            let bridge = queue
            pendingRetune = PendingRetune(
                kind: kind, anchor: anchor, bridge: Set(bridge.map(\.id)),
                bridgePieces: Set(bridge.compactMap { $0.cloudRun?.pieceID }),
                bridgeFingerprints: Set(bridge.compactMap { $0.cloudRun?.layout.fingerprint }),
                ladderEnd: ladderEnd(from: anchor),
                lastUnit: reading.map { PendingRetune.UnitMark(item: item.id, run: $0.reading.runIndex) })
            ramp = .retune(anchor: anchor, cutDone: false)
            traceStage(.retuneAnchored, characters: lead.map { Int(($0 * 1_000).rounded()) })
            await evaluateRetuneCut()
        case .titlePause(let pause):
            // Nothing of the old settings is heard yet past the pause: the bridge is what is
            // queued behind it.
            openTrace(.retune)
            let bridge = queue
            pendingRetune = PendingRetune(
                kind: kind, anchor: pause.next, bridge: Set(bridge.map(\.id)),
                bridgePieces: Set(bridge.compactMap { $0.cloudRun?.pieceID }),
                bridgeFingerprints: Set(bridge.compactMap { $0.cloudRun?.layout.fingerprint }),
                ladderEnd: ladderEnd(from: pause.next))
            ramp = .retune(anchor: pause.next, cutDone: false)
            traceStage(.retuneAnchored)
            await evaluateRetuneCut()
        }
    }

    /// Playing with nothing heard yet (loading, waiting for the network): nothing old plays,
    /// so the new settings take over at the playhead now.
    private func retuneAtOnce() async {
        openTrace(.retune)
        pendingRetune = nil
        await dropQueue()
        assembly = .fresh(at: playhead)
        ramp = .retune(anchor: playhead, cutDone: true)
        traceStage(.retuneAnchored, characters: 0)
        traceStage(.retuneCut)
        await fillQueue()
        await afterFill()
    }

    // MARK: - The cut

    /// Looks for the cut (design-2 §1.4): on every `ChapterAudio`, at every unit boundary of
    /// the item playing, when an item starts or ends, and shortly after a response whose
    /// first audio was not in yet. The first unit boundary of the item playing at least
    /// `cutMarginSeconds` ahead, or the item's end, whose sentence has the new settings'
    /// audio to enter (stored, or arriving with its first decode window delivered) is cut
    /// at. None found: the old audio plays on; once the playhead has passed the ladder's
    /// first two steps the anchor moves once. When no old audio is left in the queue, the
    /// retune is over (what plays now is new audio, the wait, or the on-device voice).
    func evaluateRetuneCut() async {
        guard let pending = pendingRetune, lifecycle.phase == .playing else { return }
        retuneRecheckDeadline = nil
        guard let playingIndex = queue.firstIndex(where: \.hasStarted) else {
            if !queue.contains(where: { pending.bridge.contains($0.id) }) { await finishRetune() }
            return
        }
        let playing = queue[playingIndex]
        guard pending.bridge.contains(playing.id) else {
            await finishRetune()
            return
        }
        var candidates: [(sentence: SentencePosition, cut: (sample: Int, unit: Int)?)] = []
        if case .cloud(let run) = playing.content, let read = await readPosition(), read.reading.itemIndex == playingIndex {
            let (position, reading) = read
            let mark = PendingRetune.UnitMark(item: playing.id, run: reading.runIndex)
            if let last = pendingRetune?.lastUnit, last != mark { traceStage(.retuneBoundaryMissed, repeats: true) }
            pendingRetune?.lastUnit = mark
            var unit = CloudItemPlanner.nextUnitIndex(after: reading.runIndex, plan: run.plan, layout: run.layout)
            while let offset = unit {
                let start = run.layout.entryStarts[run.plan.firstEntry + offset]
                if start >= position.seconds + RetuneDefaults.cutMarginSeconds {
                    candidates.append((
                        SentencePosition(chapterIndex: run.chapterIndex, sentenceIndex: run.plan.sentences[offset]),
                        (CanonicalAudio.sampleCount(forSeconds: start), offset)))
                }
                unit = CloudItemPlanner.nextUnitIndex(after: offset, plan: run.plan, layout: run.layout)
            }
        } else if let last = pendingRetune?.lastUnit, last.item != playing.id {
            traceStage(.retuneBoundaryMissed, repeats: true)
            pendingRetune?.lastUnit = PendingRetune.UnitMark(item: playing.id, run: 0)
        }
        // The item's end, unless new audio is queued behind it already (then the cut is in
        // place, and the retune ends when that item starts).
        let next = playingIndex + 1
        if !queue.indices.contains(next) || pending.bridge.contains(queue[next].id) {
            candidates.append((sentenceAfter(itemAt: playingIndex), nil))
        }
        var recheck = false
        for candidate in candidates {
            switch await enterable(candidate.sentence, for: pending) {
            case .yes:
                await cut(playingIndex, at: candidate.sentence, cut: candidate.cut)
                return
            case .notYet:
                recheck = true
            case .no:
                continue
            }
        }
        if recheck {
            retuneRecheckDeadline = now + Self.retuneRecheckSeconds
            armTimer()
        }
        if let current = pendingRetune, !current.reanchored, playhead > current.ladderEnd {
            await reanchor()
        }
    }

    private enum Enterable {
        case yes, notYet, no
    }

    /// Whether the new settings' audio can be entered at `sentence`: a current voice's
    /// piece the pending retune accepts, at an entry point, and for a response still
    /// arriving, its first decode window delivered.
    private func enterable(_ sentence: SentencePosition, for pending: PendingRetune) async -> Enterable {
        guard let audio = book?.audio[sentence.chapterIndex],
              let candidate = cloudCandidate(for: sentence.sentenceIndex, in: audio),
              pending.accepts(candidate.layout),
              CloudItemPlanner.plan(planInput(for: candidate, in: audio, record: nil, mayBackUp: false)) != nil
        else { return .no }
        guard let arriving = candidate.arriving, candidate.entryIndex == 0 else { return .yes }
        let progress = await arriving.bytes.progress()
        return progress.hasEnded || progress.availableBytes >= Self.firstDecodeWindowBytes ? .yes : .notYet
    }

    /// Cuts over at `sentence`: the item playing is truncated at the boundary (`cut`, nil at
    /// its end), what is queued after it is dropped, and assembly goes on from `sentence`
    /// with the new audio.
    private func cut(_ playingIndex: Int, at sentence: SentencePosition, cut: (sample: Int, unit: Int)?) async {
        let playing = queue[playingIndex]
        var cursor = assembly
        if let cut, case .cloud(var run) = playing.content {
            await dependencies.renderer.truncate(playing.id, atSample: cut.sample)
            run.plan.sentences.removeSubrange(cut.unit...)
            run.plan.endSample = cut.sample
            run.plan.endsTitle = false
            queue[playingIndex].content = .cloud(run)
            cursor = AssemblyCursor(next: sentence, previous: .cloud)
        } else if queue.indices.contains(playingIndex + 1) {
            cursor = resumeCursor(for: queue[playingIndex + 1], at: playingIndex + 1)
        }
        cursor.next = sentence
        await truncateTail(from: playingIndex + 1, resumingAt: cursor)
        await finishRetune()
        await fillQueue()
        await afterFill()
        await follow()
    }

    /// The retune is over: the cut was made, or no old audio is left to play.
    private func finishRetune() async {
        pendingRetune = nil
        retuneRecheckDeadline = nil
        if let ramp, ramp.isRetune { self.ramp = ramp.afterCut }
        stayed.reset(now: now)
        traceStage(.retuneCut)
        await sendDemand(force: true)
    }

    /// The one re-anchor: the ladder bought so far is behind the listener.
    private func reanchor() async {
        guard var pending = pendingRetune, let playingIndex = queue.firstIndex(where: \.hasStarted) else { return }
        var anchor = sentenceAfter(itemAt: playingIndex)
        if case .cloud(let run) = queue[playingIndex].content, let read = await readPosition(),
           read.reading.itemIndex == playingIndex,
           let found = Self.unitStart(
               in: run, after: read.reading.runIndex, atLeast: read.position.seconds + RetuneDefaults.cutLeadSeconds) {
            anchor = SentencePosition(chapterIndex: run.chapterIndex, sentenceIndex: found.sentence)
        }
        pending.anchor = anchor
        pending.reanchored = true
        pending.ladderEnd = ladderEnd(from: anchor)
        pendingRetune = pending
        ramp = .retune(anchor: anchor, cutDone: false)
        traceStage(.retuneReanchored)
        await sendDemand(force: true)
    }

    // MARK: - Helpers

    /// The first unit of `run` after the one at `runIndex` that starts at or after
    /// `seconds` on the piece's timeline: its first sentence and start.
    static func unitStart(
        in run: CloudRun, after runIndex: Int, atLeast seconds: TimeInterval
    ) -> (sentence: Int, seconds: TimeInterval)? {
        var unit = CloudItemPlanner.nextUnitIndex(after: runIndex, plan: run.plan, layout: run.layout)
        while let offset = unit {
            let start = run.layout.entryStarts[run.plan.firstEntry + offset]
            if start >= seconds { return (run.plan.sentences[offset], start) }
            unit = CloudItemPlanner.nextUnitIndex(after: offset, plan: run.plan, layout: run.layout)
        }
        return nil
    }

    /// The sentence that plays after the queued item at `index`: the next item's first, or
    /// where assembly goes on.
    func sentenceAfter(itemAt index: Int) -> SentencePosition {
        guard queue.indices.contains(index + 1) else { return assembly.next }
        let next = queue[index + 1]
        return next.sentences.first ?? next.resumePoint
    }

    /// The last sentence of the anchor sentence and a first-size piece after it, by the
    /// sentences' characters: what the ladder's first two steps buy.
    func ladderEnd(from anchor: SentencePosition) -> SentencePosition {
        guard let chapter = book?.chapters[anchor.chapterIndex] else { return anchor }
        let sentences = chapter.sentences(speakingTitle: preferences.speaksChapterTitles)
        guard sentences.indices.contains(anchor.sentenceIndex) else { return anchor }
        var index = anchor.sentenceIndex
        var characters = 0
        while index + 1 < sentences.count, characters < FirstRequestSize.defaultCharacters {
            index += 1
            characters += sentences[index].characterCount
        }
        return SentencePosition(chapterIndex: anchor.chapterIndex, sentenceIndex: index)
    }

    /// Paused by the user, an interruption or the sleep timer (not stopped, not idle).
    var isPaused: Bool {
        switch lifecycle.phase {
        case .pausedReady, .pausedCold, .interrupted: true
        case .idle, .stopped, .playing: false
        }
    }

    /// Something queued was made with settings that are no longer current: a retune still
    /// pending, a change made while paused, or an on-device sentence at another speed.
    var queueHoldsStaleAudio: Bool {
        if retuneOnPlay || pendingRetune != nil { return true }
        let rate = localRate
        return queue.contains { item in
            if case .local(let local) = item.content { return local.rate != rate }
            return false
        }
    }
}
