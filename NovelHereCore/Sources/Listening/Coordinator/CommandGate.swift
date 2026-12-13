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
@MainActor
final class CommandGate {
    /// A read awaited inside the gate: from `deadline` on it gives way to urgent work.
    private struct Yielding {
        var deadline: ContinuousClock.Instant
        var cancel: @MainActor () -> Void
    }

    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Urgent work waiting to enter.
    private var urgentWaiting = 0
    private var yielding: Yielding?
    private var givingWay: Task<Void, Never>?

    /// Urgent work waits to enter: a read inside the gate gives way to it, or just did.
    var urgentWorkWaits: Bool { urgentWaiting > 0 }

    /// Nothing runs and nothing waits.
    var isIdle: Bool { !isBusy && waiters.isEmpty }

    /// Runs `work` once everything that entered before it has left, in arrival order.
    /// `urgent`: a read awaited inside the gate gives way to it (`value(of:givingWayAfter:)`).
    func run<Value, Failure: Error>(
        urgent: Bool = false, _ work: () async throws(Failure) -> Value
    ) async throws(Failure) -> Value {
        await enter(urgent: urgent)
        defer { leave() }
        return try await work()
    }

    /// The value of `read` for work inside the gate. The work waits for it without a limit
    /// while nothing urgent waits at the gate. Once the read has lasted `grace` (a chapter
    /// comes in milliseconds unless its replacements take long; under the grace a command
    /// that happens to arrive changes nothing) and urgent work waits, or arrives, the read
    /// is canceled, and returns what a canceled read returns.
    func value<Value: Sendable>(of read: Task<Value, Never>, givingWayAfter grace: Duration) async -> Value {
        yielding = Yielding(deadline: .now + grace) { read.cancel() }
        if urgentWaiting > 0 { giveWay() }
        defer {
            yielding = nil
            givingWay?.cancel()
            givingWay = nil
        }
        return await read.value
    }

    private func giveWay() {
        guard let yielding, givingWay == nil else { return }
        givingWay = Task {
            do { try await Task.sleep(until: yielding.deadline) } catch { return }
            yielding.cancel()
        }
    }

    private func enter(urgent: Bool) async {
        guard isBusy else {
            isBusy = true
            return
        }
        if urgent {
            urgentWaiting += 1
            giveWay()
        }
        await withCheckedContinuation { waiters.append($0) }
        if urgent { urgentWaiting -= 1 }
    }

    private func leave() {
        if waiters.isEmpty {
            isBusy = false
        } else {
            waiters.removeFirst().resume()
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
    /// The read ended because nobody waited for it past its grace (`ChapterReadWaiter
    /// .nobody`): its chapter is not known not to come.
    var wasLetGo = false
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
