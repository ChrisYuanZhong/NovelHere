import Foundation
import ListeningContracts
import ListeningShared

/// One item the coordinator has handed to the renderer and not yet seen end: what it plays,
/// so that a `RenderPosition` in it can be turned into a sentence. Ids of items removed by a
/// seek, a reset or a hand-off are forgotten with them, so their late events change nothing.
struct QueuedItem {
    enum Content {
        case cloud(CloudRun)
        /// `JoinPolicy.titlePauseSeconds` of silence after a spoken title (PLAN 6.11).
        case titlePause(TitlePause)
        case local(LocalItem)
    }

    let id: RenderItemID
    var content: Content
    var hasStarted = false
    /// Index into `sentences` of the last sentence the playhead reached in this item.
    var reached: Int?
    /// It plays a piece that arrived and was not kept (decision 81): nothing is queued
    /// behind it, and its end resumes playback at `failureResumePoint`.
    var lostItsPiece = false
    /// What spoke the last sentence before this item in continuous listening
    /// (`AssemblyCursor.lastSource` when it was queued): what an item made again in its
    /// place follows.
    var lastSourceBefore = AssemblyCursor.Previous.none

    /// The sentences the item speaks, in order (none for a title pause).
    var sentences: [SentencePosition] {
        switch content {
        case .cloud(let run):
            run.plan.sentences.map { SentencePosition(chapterIndex: run.chapterIndex, sentenceIndex: $0) }
        case .titlePause:
            []
        case .local(let item):
            [item.position]
        }
    }

    /// The sentence playback goes on from when this item and the ones after it are dropped
    /// before they start.
    var resumePoint: SentencePosition {
        switch content {
        case .cloud(let run): SentencePosition(chapterIndex: run.chapterIndex, sentenceIndex: run.requestedSentence)
        case .titlePause(let pause): pause.next
        case .local(let item): item.position
        }
    }

    /// Where playback goes on when the item ends before its audio played to its end: its
    /// source threw (a piece removed, a read that failed, a transfer that broke), its
    /// arriving piece was not kept (decision 81), or it was cut off while it played
    /// (`PlaybackCoordinator.cutPoint`). The sentence it was playing is read again from its
    /// start: the start of the unit `reached` is in.
    ///
    /// In a piece still arriving that is a unit earlier. There the highlight, and `reached`
    /// with it, follows the aligner's estimates, which can run ahead of the audio, and the
    /// audio ran out at the arrival edge, where the last end the aligner was sure of may be
    /// a pause inside a sentence. So playback goes on one unit before the one `reached` is
    /// in, units bounded by the ends the alignment confirmed (`PieceLayout.entryPoints`, the
    /// item's first entry always): one placement error costs a sentence said again, never
    /// one passed over.
    var failureResumePoint: SentencePosition {
        guard let reached, sentences.indices.contains(reached) else { return sentences.first ?? resumePoint }
        guard case .cloud(let run) = content, run.layout.isArriving else { return sentences[reached] }
        let unitStarts = (0...reached).filter { offset in
            let entry = run.plan.firstEntry + offset
            return offset == 0 || (run.layout.entryPoints.indices.contains(entry) && run.layout.entryPoints[entry])
        }
        return sentences[unitStarts.dropLast().last ?? 0]
    }

    var chapterIndex: Int {
        switch content {
        case .cloud(let run): run.chapterIndex
        case .titlePause(let pause): pause.next.chapterIndex
        case .local(let item): item.position.chapterIndex
        }
    }

    var isLocal: Bool {
        if case .local = content { return true }
        return false
    }

    var isTitlePause: Bool {
        if case .titlePause = content { return true }
        return false
    }

    var cloudRun: CloudRun? {
        if case .cloud(let run) = content { return run }
        return nil
    }
}

/// A run of one cloud piece.
struct CloudRun {
    let chapterIndex: Int
    /// The sentence the item was made for; the plan may begin earlier, at the entry point
    /// of its skip unit.
    let requestedSentence: Int
    var layout: PieceLayout
    var plan: CloudItemPlan
    /// `PieceRecord.speechLevelDBFS`, when the item was made.
    let speechLevelDBFS: Double?

    var pieceID: UUID { layout.pieceID }
}

struct TitlePause {
    /// The first sentence after the title.
    let next: SentencePosition
}

/// One sentence spoken by an on-device voice.
struct LocalItem {
    let position: SentencePosition
    let voice: LocalVoice
    /// Seconds of audio (spoken at `rate`, played at 1x).
    let duration: TimeInterval
    /// The listening speed it was rendered at (design-2 §1.9).
    let rate: Double
}
