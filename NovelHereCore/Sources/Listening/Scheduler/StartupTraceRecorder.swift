import Foundation
import ListeningContracts
import ListeningShared
import TTSControl

/// The scheduler's part of the startup trace (design-2 §2.4): the stages between the
/// coordinator's demand and the first audio, measured from the trace's t0 on the same
/// clock and recorded as `DiagnosticEvent.startup` (numbers and enums only). One trace is
/// open at a time: the one the demand carries. Each stage is recorded once; the request,
/// response and arrival stages belong to the first request sent while the trace is open.
/// The coordinator closes a trace (`audioStarted`, `retuneCut`, `gaveUp`); the recorder
/// stops with the first demand that carries another trace or none, and 30 s after t0.
struct StartupTraceRecorder: Sendable {
    /// Seconds after t0 at which the scheduler stops recording a trace (the coordinator
    /// gives up then).
    static let giveUpSeconds: TimeInterval = 30

    struct Open: Sendable {
        let trace: DemandTrace
        let kind: StartupDiagnostic.Kind
        var recorded: Set<StartupDiagnostic.Stage> = []
        /// The gate's reasons for holding text back since the trace opened, in order, each
        /// once (`permitGranted.waitedFor`).
        var waitedFor: [StartupDiagnostic.WaitReason] = []
        /// The flight of the trace's first request.
        var flight: UInt64?
    }

    private(set) var open: Open?

    /// The trace kind a ramp says: a start, a seek or a retune; a start without one.
    static func kind(of ramp: Ramp?) -> StartupDiagnostic.Kind {
        switch ramp?.kind {
        case .seek: .seek
        case .retune: .retune
        case .start, nil: .start
        }
    }

    /// A demand arrived: true when it opened a trace.
    mutating func noteDemand(_ demand: ListeningDemand) -> Bool {
        guard let trace = demand.trace else {
            open = nil
            return false
        }
        guard open?.trace != trace else { return false }
        open = Open(trace: trace, kind: trace.kind ?? Self.kind(of: demand.ramp))
        return true
    }

    /// Whether `stage` is still to be recorded for the open trace (of `flight`, for the
    /// stages of a request).
    func wants(_ stage: StartupDiagnostic.Stage, flight: UInt64? = nil, now: TimeInterval) -> Bool {
        guard let open, !open.recorded.contains(stage), now - open.trace.startedAt <= Self.giveUpSeconds else {
            return false
        }
        if let flight { return open.flight == flight }
        return true
    }

    /// Records `stage` once, `characters` as the stage says (`StartupDiagnostic.characters`).
    mutating func record(
        _ stage: StartupDiagnostic.Stage, flight: UInt64? = nil, characters: Int? = nil, now: TimeInterval,
        to diagnostics: any DiagnosticsSink
    ) {
        guard wants(stage, flight: flight, now: now), var open else { return }
        open.recorded.insert(stage)
        diagnostics.record(.startup(StartupDiagnostic(
            trace: open.trace.id, kind: open.kind, stage: stage, seconds: now - open.trace.startedAt,
            characters: characters, waitedFor: stage == .permitGranted ? open.waitedFor : [])))
        self.open = open
    }

    /// The gate held text back while the trace was open.
    mutating func noteHold(_ reason: HoldReason) {
        guard var open, !open.recorded.contains(.permitGranted) else { return }
        let reason = StartupDiagnostic.WaitReason(reason)
        if !open.waitedFor.contains(reason) { open.waitedFor.append(reason) }
        self.open = open
    }

    /// The trace's first request: its response stages are recorded for this flight.
    mutating func noteRequest(_ flight: UInt64) {
        guard var open, open.flight == nil else { return }
        open.flight = flight
        self.open = open
    }
}
