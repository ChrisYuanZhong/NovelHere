import AudioCodec
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import TTSControl
import TTSPlanning

/// One text request from `CloudGate.beginText` to its settlement: what was sent and for
/// whom, and what has arrived of its response. Kept by `SynthesisScheduler` by `id` and
/// changed only on its actor; the request's own pump hands it the provider's events in order.
struct RequestFlight: Sendable {
    let id: UInt64
    let token: TextToken<String>
    let requestID: SynthesisRequestID
    let config: ConfigRoster.Usable
    let keys: KeyResources
    /// The limiter slot the request holds, with the limiter that granted it.
    let slot: KeyLimiter.Slot
    let piece: PlannedPiece
    let priority: PlanningPriority
    let purpose: TextPurpose
    let chapter: ChapterKey
    /// The chapter's sentences the piece was planned from.
    let sentences: [TTSSentence]
    /// Audio seconds per character of the voice when the piece was planned.
    let secondsPerCharacter: Double
    /// When it was sent (the scheduler's clock): a download's background progress counts
    /// the time a slow server takes (`DownloadInFlight.elapsedSeconds`).
    let sentAt: TimeInterval
    let handoff: HandoffPlanner.Target?
    let receiver: FlightReceiver
    /// The transport hint the request runs with now (`SynthesisScheduler.rankFlights`).
    var transportPriority: TransportPriority
    /// Set for a request of the running download (design-3 §6.1): its config is the
    /// download's frozen voice, it is never superseded by playback's speed or voice, and its
    /// stored piece is told to the runner (`DownloadEvent.stored`).
    var downloadID: DownloadID?

    /// Set once `UsageLedger.reserve` returned; the pump starts after that.
    var reservation: ReservationID?
    var head: ResponseHead?
    /// Opened at `responseStarted` for a 2xx audio answer.
    var sink: (any PieceSink)?
    var analyzer: PieceAnalyzer?
    var analysis: Task<AnalyzedAudio, any Error>?
    /// Why the store did not take the whole response; nil while it does. The response is
    /// still received to its end.
    var storeLoss: StoreLoss?
    /// Its transfer broke (decision 81): nothing of it is kept, and from the moment the
    /// scheduler hears of it playback no longer finds it arriving, so that an item whose
    /// audio ran out is never assembled again from the same bytes.
    var transferBroke = false
    var bytesReceived = 0
    var bytesSinceOffsets = 0
    var provisionalOffsets: [StoredPiece.SentenceOffset]?
    /// When `provisionalOffsets` were last refreshed, and when a refresh held back by
    /// `SchedulerTuning.arrivingRefreshSeconds` is due.
    var offsetsRefreshedAt: TimeInterval?
    var offsetsDueAt: TimeInterval?
    /// `provider.cancel` was called on `CancellationAdvice.mayCancel` (rule 5).
    var canceledBecauseNetworkWentAway = false
    /// When to ask `CloudGate.cancellationAdvice` again (`.recheck(at:)`).
    var recheckAt: TimeInterval?
    /// Its fingerprint stopped being current and it gave up its limiter class slot
    /// (`KeyLimiter.Slot.yieldClassSlot`, design-2 §1.5).
    var classSlotYielded = false
    /// The shown text of its book changed while it was in flight (`BookTextChange
    /// .textChanged`, decision 121): `piece.sentenceRange` counts in the sentences it was
    /// planned from, which may no longer be the chapter's (`matches`).
    var plannedBeforeTextChange = false

    /// The speed the audio is made at (the SSML prosody rate), 1 without one: the pause
    /// thresholds of the analysis are divided by it above 1× (design-2 §1.7).
    var speed: Double { SynthesisScheduler.speed(of: config.fingerprint) }

    /// Bytes per second of the response's format (design-2 §7.6): its provisional offsets
    /// are refreshed after one second of audio.
    var bytesPerSecond: Int { SchedulerTuning.bytesPerSecond(of: config.voice) }

    /// Whether the response has started to arrive as audio that playback may read.
    var isArriving: Bool { sink != nil && storeLoss == nil && !transferBroke }

    /// The piece as planned, for `AudioStore.openSink`, which stamps
    /// its `createdAt` with the store's clock.
    var plannedPiece: StoredPiece {
        StoredPiece(
            bookID: chapter.bookID, chapterIndex: chapter.chapterIndex, utf16Range: piece.utf16Range,
            sentences: piece.sentences, fingerprint: config.fingerprint, duration: 0, byteCount: 0,
            createdAt: .distantPast)
    }

    /// Whether `piece.sentenceRange` names the same sentences in `current`, the chapter's
    /// sentences as they are now, as in the sentences the piece was planned from (decision
    /// 121): each at the same place in the stored text, with the same TTS text. Always for a
    /// flight no text change passed over: its indices are the chapter's.
    ///
    /// After a change of the book's text replacements the chapter may be split otherwise,
    /// and an index of the old split names another sentence, or none; or a sentence may stand
    /// where it stood and say something else. For a flight that does not match, nothing is
    /// recorded under its indices when it settles (`SynthesisScheduler.indicesHold`), and
    /// what it is bringing is counted sentence by sentence (`sentencesInFlight(in:)`). Its
    /// audio is stored all the same and serves, by hash, the sentences that kept their text.
    func matches(_ current: [TTSSentence]) -> Bool {
        guard plannedBeforeTextChange else { return true }
        return namesSameSentences(current) && piece.sentenceRange.allSatisfy { sentences[$0].hash == current[$0].hash }
    }

    /// Whether `piece.sentenceRange` names, in `current`, sentences at the same places in
    /// the stored text as the ones the piece was planned from, whatever they say now: the
    /// chapter is split there as it was (decision 121). What playback is told of an arriving
    /// response goes by this (`arriving(in:)`), as the coordinator's own test of a split does
    /// (`BookSession.isOfSplit`). Always for a flight no text change passed over.
    func namesSameSentences(_ current: [TTSSentence]) -> Bool {
        guard plannedBeforeTextChange else { return true }
        guard piece.sentenceRange.upperBound <= current.count, piece.sentenceRange.upperBound <= sentences.count else {
            return false
        }
        return piece.sentenceRange.allSatisfy { sentences[$0].storedRange == current[$0].storedRange }
    }

    /// The sentences of `current`, the chapter's sentences as they are now, that this
    /// request is bringing audio for: `piece.sentenceRange` when it still names them
    /// (`matches`); else those inside the piece's range of the stored text that say what a
    /// sentence of the piece says (by TTS-text hash, as stored audio serves sentences;
    /// decision 121). Planning counts them as on their way, so text whose audio is coming is
    /// not bought a second time under its new indices. A sentence in that range whose text
    /// changed is not among them: this request will never bring its audio, so it is a hole
    /// at once and is bought without waiting for the old request to end. They need not be
    /// next to each other, hence a set.
    func sentencesInFlight(in current: [TTSSentence]) -> RangeSet<Int> {
        if matches(current) { return RangeSet(piece.sentenceRange) }
        let bringing = Set(piece.sentenceRange.clamped(to: 0..<sentences.count).map { sentences[$0].hash })
        var lower = 0
        while lower < current.count, current[lower].storedRange.lowerBound < piece.utf16Range.lowerBound { lower += 1 }
        var result = RangeSet<Int>()
        var index = lower
        while index < current.count, current[index].storedRange.upperBound <= piece.utf16Range.upperBound {
            if bringing.contains(current[index].hash) { result.insert(contentsOf: index..<index + 1) }
            index += 1
        }
        return result
    }

    /// `arriving`, when the piece's sentence indices still name sentences at the same places
    /// of the stored text in `current`, the chapter's sentences as they are now
    /// (`namesSameSentences`); nil for a flight planned on another split of the chapter,
    /// whose audio playback would say under other sentences.
    ///
    /// A change that only reworded a sentence of the piece keeps it announced (decision
    /// 121): playback may be playing this very response, and a piece being stored is never
    /// left out of what it is told (`PlaybackCoordinator.updateQueuedRuns` would take the
    /// item for one whose piece was not kept, and say a sentence twice). What plays out of it
    /// says the old wording once, as everything queued does when a text replacement leaves
    /// the sentences where they are; an item of it not yet started is assembled again when
    /// the response has settled and the reworded sentence is a hole, which the scheduler
    /// buys meanwhile (`sentencesInFlight(in:)`).
    func arriving(in current: [TTSSentence]) -> ArrivingPiece? {
        namesSameSentences(current) ? arriving : nil
    }

    /// `ChapterAudio.arriving` for this response, while it arrives. Its sentence indices are
    /// those of the sentences it was planned from: `arriving(in:)` for what playback is told.
    var arriving: ArrivingPiece? {
        guard isArriving, let sink else { return nil }
        return ArrivingPiece(
            pieceID: sink.pieceID, configID: config.id, fingerprint: config.fingerprint,
            sentenceRange: piece.sentenceRange,
            spokenSentences: piece.sentenceRange.filter { !sentences[$0].isSkipped }, bytes: sink.bytes,
            provisionalOffsets: provisionalOffsets)
    }
}

/// Why the store did not take the whole of a response the network delivered. Such a
/// request is settled with the gate by the transport alone (PLAN 6.7 "What an attempt
/// costs" is about the network), and with the ledger by what was kept.
enum StoreLoss: Sendable, Equatable {
    /// The book was deleted while the response arrived (`forgetBook`, then
    /// `AudioStore.removeBook`): the listener threw the audio away. The request counts as
    /// received, as one that ended a moment before the deletion would.
    case bookRemoved
    /// The store could not open, write or end the piece (a full disk, an index that
    /// refuses): the audio was bought and not kept. Lost in the ledger (PLAN 6.6: received
    /// is "sentences whose audio was kept") but not in its loss record, which is about the
    /// link (`UsageLedger.settle(recordsLoss:)`); no new text until the store takes a piece
    /// again (`SynthesisScheduler.holdStore`).
    case storeFailed
}

/// The `SynthesisReceiver` of one request: queues its events in order for the request's
/// pump and counts them for `WorkTracker` until they are handled. Nothing is accepted after
/// `finished`, as the provider contract says.
final class FlightReceiver: SynthesisReceiver {
    let queue = SynthesisEventQueue()
    private let work: WorkTracker
    private let isFinished = Mutex(false)

    init(work: WorkTracker) {
        self.work = work
    }

    func receive(_ event: SynthesisEvent) {
        let accepted = isFinished.withLock { finished -> Bool in
            guard !finished else { return false }
            if case .finished = event { finished = true }
            return true
        }
        guard accepted else { return }
        work.begin()
        queue.receive(event)
    }
}
