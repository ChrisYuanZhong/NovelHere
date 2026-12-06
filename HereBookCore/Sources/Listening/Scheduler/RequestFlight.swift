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

    /// The speed the audio is made at (the SSML prosody rate), 1 without one: the pause
    /// thresholds of the analysis are divided by it above 1× (design-2 §1.7).
    var speed: Double { SynthesisScheduler.speed(of: config.fingerprint) }

    /// Bytes per second of the response's format (design-2 §7.6): its provisional offsets
    /// are refreshed after one second of audio.
    var bytesPerSecond: Int { SchedulerTuning.bytesPerSecond(of: config.voice) }

    /// Whether the response has started to arrive as audio that playback may read.
    var isArriving: Bool { sink != nil && storeLoss == nil && !transferBroke }

    /// The piece as planned, for `AudioStore.openSink` and `recordUnusable`, which stamp
    /// its `createdAt` with the store's clock.
    var plannedPiece: StoredPiece {
        StoredPiece(
            bookID: chapter.bookID, chapterIndex: chapter.chapterIndex, utf16Range: piece.utf16Range,
            sentences: piece.sentences, fingerprint: config.fingerprint, duration: 0, byteCount: 0,
            createdAt: .distantPast)
    }

    /// `ChapterAudio.arriving` for this response, while it arrives.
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
