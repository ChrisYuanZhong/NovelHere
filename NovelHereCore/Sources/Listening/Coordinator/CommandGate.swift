/// Lets the coordinator's work in one piece at a time. Commands, renderer and scheduler
/// events, due timers and finished on-device renders all enter through it and keep it
/// across their `await`s, so none of them resumes into state another one changed halfway
/// (main-actor reentrancy). Work inside the gate never enters it again.
///
/// One wait inside the gate has no bound: a chapter of the book's text, which waits for the
/// book's text replacements, and those have no time limit (decision 121). Everything else
/// would queue behind it, Pause, Close and the open of another book included, for as long
/// as a rule that does not end stays as it is. So that wait gives way (`value(of:
/// givingWayAfter:)`): once it has lasted a while and urgent work (a command of the
/// listener's) waits at the gate, the read is canceled, the work that awaited it treats
/// the chapter as one it cannot have now, and the command is carried out.
///
/// A read the listener waits to hear something from (a play that waits for its chapter)
/// gives way only to such work. Work that asks for less (`Urgency.overUnwaitedReads`: the
/// reader's rest, a question about the place) would queue behind it without a bound, and
/// whoever awaits that work with it (Siri's Where Am I, the reader's button that opens
/// the player). So that work gives way instead: once the read has lasted its grace, the
/// work leaves the queue without having run (`runUnlessListenerWaits`), and its caller
/// goes by what is known.
@MainActor
final class CommandGate {
    /// How much a piece of work that waits at the gate asks of a read awaited inside it.
    enum Urgency: Comparable {
        /// It waits for the read, however long that takes.
        case none
        /// Work nobody asked for by a command (the reader's rest, which puts the open book
        /// where its next play starts; a question about the place): a read nobody waits to
        /// hear anything from gives way to it, a read the listener waits for does not
        /// (`readIsWaitedFor`). The listener's play is not given up because the text came
        /// to rest. Behind such a read this work is turned away instead, so it never waits
        /// without a bound; entered only through `runUnlessListenerWaits`.
        case overUnwaitedReads
        /// What must reach the audio now, or a change the listener made that is no command
        /// about what plays (an interruption, a route that went away, a speed, a setting):
        /// every read gives way to it.
        case urgent
        /// A command of the listener's that takes the place of what waits (Pause, Stop,
        /// Close, an open, a play, a move): every read gives way to it, and the read says so
        /// (`readGaveWayToListener`), so the command that waited for the read ends without
        /// a failure to tell anybody about.
        case listenerCommand
    }

    /// A read awaited inside the gate: from `deadline` on it gives way to urgent work.
    private struct Yielding {
        var deadline: ContinuousClock.Instant
        var cancel: @MainActor () -> Void
    }

    /// Work waiting to enter: what it asks of a read, and its continuation, resumed with
    /// true at its turn and with false when it is turned away (`turnAway`).
    private struct Waiter {
        var urgency: Urgency
        var continuation: CheckedContinuation<Bool, Never>
    }

    private var isBusy = false
    private var waiters: [Waiter] = []
    private var yielding: Yielding?
    /// Decides at the read's deadline who gives way: the read, or the work behind it that
    /// asks for less than the read gives way to (`settleAtDeadline`).
    private var atDeadline: Task<Void, Never>?
    /// The listener waits to hear something because of the read awaited now
    /// (`PlaybackCoordinator.showWaitForReadUnderWay`): it does not give way to
    /// `Urgency.overUnwaitedReads`.
    private var readIsWaitedFor = false
    /// The read last awaited was canceled here while a command of the listener's
    /// (`Urgency.listenerCommand`) waited to enter: it gave way to that command.
    private(set) var readGaveWayToListener = false

    /// Urgent work waits to enter: a read inside the gate gives way to it, or just did.
    var urgentWorkWaits: Bool { waits(atLeast: .urgent) }

    /// Nothing runs and nothing waits.
    var isIdle: Bool { !isBusy && waiters.isEmpty }

    private func waits(atLeast urgency: Urgency) -> Bool {
        waiters.contains { $0.urgency >= urgency }
    }

    /// Work waits behind a read the listener waits for that does not give way to it.
    private var readTurnsWorkAway: Bool {
        self.yielding != nil && readIsWaitedFor && waiters.contains { $0.urgency == .overUnwaitedReads }
    }

    /// Work waits that the read awaited now gives way to.
    private var readMustGiveWay: Bool {
        waits(atLeast: readIsWaitedFor ? .urgent : .overUnwaitedReads)
    }

    /// Runs `work` once everything that entered before it has left, in arrival order.
    /// `urgency`: what a read awaited inside the gate does while this waits to enter
    /// (`value(of:givingWayAfter:)`).
    func run<Value, Failure: Error>(
        urgency: Urgency = .none, _ work: () async throws(Failure) -> Value
    ) async throws(Failure) -> Value {
        assert(urgency != .overUnwaitedReads, "enter through runUnlessListenerWaits")
        _ = await enter(urgency)
        defer { leave() }
        return try await work()
    }

    /// `run` for work that overtakes only the reads nobody waits to hear anything from
    /// (`Urgency.overUnwaitedReads`). Nil, with `work` not run, when it waited for its turn
    /// behind a read the listener waits for, awaited now or begun meanwhile, for as long
    /// as that read's grace (counted from the read's start): such a read has no time limit
    /// (decision 121), and this work is not worth ending it, nor worth waiting that long.
    func runUnlessListenerWaits<Value>(_ work: () async -> Value) async -> Value? {
        guard await enter(.overUnwaitedReads) else { return nil }
        defer { leave() }
        return await work()
    }

    /// The value of `read` for work inside the gate. The work waits for it without a limit
    /// while nothing urgent waits at the gate. Once the read has lasted `grace` (a chapter
    /// comes in milliseconds unless its replacements take long; under the grace a command
    /// that happens to arrive changes nothing) and work it gives way to waits, or arrives,
    /// the read is canceled, and returns what a canceled read returns.
    ///
    /// `isWaitedFor`: the listener waits to hear something because of the read
    /// (`Urgency.overUnwaitedReads`); `readBecameWaitedFor` says so later.
    func value<Value: Sendable>(
        of read: Task<Value, Never>, givingWayAfter grace: Duration, isWaitedFor: Bool
    ) async -> Value {
        yielding = Yielding(deadline: .now + grace) { read.cancel() }
        readIsWaitedFor = isWaitedFor
        readGaveWayToListener = false
        settleAtDeadline()
        defer {
            yielding = nil
            atDeadline?.cancel()
            atDeadline = nil
        }
        return await read.value
    }

    /// The listener began to wait for the read awaited now: it no longer gives way to
    /// work that only overtakes reads nobody waits for, which is turned away instead.
    func readBecameWaitedFor() {
        guard yielding != nil, !readIsWaitedFor else { return }
        readIsWaitedFor = true
        // What the deadline does is decided when it comes (`settleAtDeadline`).
        settleAtDeadline()
    }

    /// At the deadline of the read awaited now, if work waits that the read gives way to,
    /// the read is canceled; else the work behind it that it does not give way to is
    /// turned away. Decided when the deadline comes, by who waits then; work that arrives
    /// after it is settled at once.
    private func settleAtDeadline() {
        guard let yielding, atDeadline == nil, readMustGiveWay || readTurnsWorkAway else { return }
        atDeadline = Task { [weak self] in
            do { try await Task.sleep(until: yielding.deadline) } catch { return }
            guard !Task.isCancelled, let self else { return }
            if self.readMustGiveWay {
                self.readGaveWayToListener = self.waits(atLeast: .listenerCommand)
                yielding.cancel()
            } else {
                // The read goes on: what arrives later is settled anew.
                self.atDeadline = nil
                if self.readTurnsWorkAway { self.turnAway() }
            }
        }
    }

    /// Takes the work that only overtakes unwaited reads out of the queue, not run.
    private func turnAway() {
        let leaving = waiters.filter { $0.urgency == .overUnwaitedReads }
        waiters.removeAll { $0.urgency == .overUnwaitedReads }
        for waiter in leaving { waiter.continuation.resume(returning: false) }
    }

    /// Waits for the turn. False when the work was turned away (`turnAway`): it did not
    /// enter and must not run.
    private func enter(_ urgency: Urgency) async -> Bool {
        guard isBusy else {
            isBusy = true
            return true
        }
        return await withCheckedContinuation { continuation in
            waiters.append(Waiter(urgency: urgency, continuation: continuation))
            settleAtDeadline()
        }
    }

    private func leave() {
        if waiters.isEmpty {
            isBusy = false
        } else {
            waiters.removeFirst().continuation.resume(returning: true)
        }
    }
}

/// A chapter read that work inside the gate waits for (`PlaybackCoordinator.readChapter`).
struct ChapterReadUnderWay {
    var bookID: String
    var index: Int
    /// Publishes the read's wait; nil while nobody waits to hear anything because of it.
    var sign: Task<Void, Never>?
    /// Who the read is for, which says what ends it besides the chapter and a command.
    var waiter = ChapterReadWaiter.work
    /// Ends the read: the work that waits for it gets `.replacementsUnfinished`.
    var cancel: @MainActor () -> Void
}

/// Who a chapter read inside the gate is for (`PlaybackCoordinator.readChapter`).
enum ChapterReadWaiter {
    /// Work inside the gate that needs the chapter: waited for until it comes or gives
    /// way to a command.
    case work
    /// Only the reader showing the book (where its Play would start, `PlaybackCoordinator
    /// .placeUnheard`): it also ends when that reader goes (`PlaybackCoordinator
    /// .setReaderBook`).
    case reader
    /// Nobody (the place of a book just stopped, with no reader on it): it also ends once
    /// it has lasted `PlaybackCoordinator.chapterReadGrace`.
    case nobody
}
