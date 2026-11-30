import Foundation
import ListeningContracts
import ListeningShared

/// A startup trace the coordinator has open (design-2 §2.4): its id, what opened it, its t0
/// on the coordinator's clock, and the stages recorded so far.
struct OpenTrace {
    let id: UInt64
    let kind: StartupDiagnostic.Kind
    let startedAt: TimeInterval
    var recorded: Set<StartupDiagnostic.Stage> = []

    /// What the demand carries, so the scheduler measures its stages from the same t0 and
    /// labels them with the same kind.
    var demandTrace: DemandTrace { DemandTrace(id: id, startedAt: startedAt, kind: kind) }
}

// The startup trace (design-2 §2.4): where the time goes from a Play, a seek while listening
// or a retune to the first audio. The coordinator opens a trace at the command, records its
// own stages (the command, the chapter, the first demand, the first item queued, the first
// audio, and a retune's anchor, missed boundaries, re-anchor and cut), and carries the
// trace in the demand for the scheduler's stages. A start or seek trace closes at
// `audioStarted`, a retune trace at `retuneCut`, either after 30 s with `gaveUp`. Every
// stage goes to the diagnostics log, which also writes it to the system log in DEBUG
// builds (category "Startup").
extension PlaybackCoordinator {
    /// A trace not closed after this long gives up.
    static let traceGiveUpSeconds: TimeInterval = 30

    /// Opens a trace of `kind` at the command just received (`commandReceived`). A trace
    /// still open is replaced: the new command is what the listener waits for now.
    func openTrace(_ kind: StartupDiagnostic.Kind) {
        let startedAt = now
        lastTraceID &+= 1
        trace = OpenTrace(id: lastTraceID, kind: kind, startedAt: startedAt)
        traceDeadline = startedAt + Self.traceGiveUpSeconds
        armTimer()
        traceStage(.commandReceived, at: startedAt)
    }

    /// Records `stage` of the open trace, once unless `repeats` (a boundary missed each
    /// time); nothing without an open trace. A closing stage closes the trace. `at` is the
    /// clock reading it happened at (now by default).
    func traceStage(
        _ stage: StartupDiagnostic.Stage, characters: Int? = nil, repeats: Bool = false, at time: TimeInterval? = nil
    ) {
        guard var open = trace else { return }
        guard repeats || open.recorded.insert(stage).inserted else { return }
        let diagnostic = StartupDiagnostic(
            trace: open.id, kind: open.kind, stage: stage, seconds: (time ?? now) - open.startedAt, characters: characters)
        dependencies.diagnostics.record(.startup(diagnostic))
        if diagnostic.closesTrace {
            trace = nil
            traceDeadline = nil
            armTimer()
        } else {
            open.recorded.insert(stage)
            trace = open
        }
    }

    /// The open trace's kind, if any.
    var traceKind: StartupDiagnostic.Kind? { trace?.kind }

    /// 30 s passed: the trace gives up.
    func traceGaveUp() {
        traceDeadline = nil
        traceStage(.gaveUp)
    }

    /// An item started: the first audio of a start or seek trace (the on-device voice's
    /// too, after `localVoiceStarted`).
    func traceAudioStarted(isLocal: Bool) {
        guard let kind = trace?.kind, kind != .retune else { return }
        if isLocal { traceStage(.localVoiceStarted) }
        traceStage(.audioStarted)
    }
}
