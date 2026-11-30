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
    var rate: Double = PlaybackRate.normal
}
