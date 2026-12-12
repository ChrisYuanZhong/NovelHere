import Foundation

/// The time one regex rule may spend matching in one text (decision 121), measured as the
/// rule's OWN running time: the processor time of the thread that matches.
///
/// Time on the wall is not the rule's doing. It also passes while the process is suspended
/// (the app left the screen in the middle of a chapter), while the device sleeps and while
/// the thread waits for a core (a download's chapters are made at low priority, and under
/// Low Power Mode or heat they wait long). A rule that takes milliseconds would then be
/// found "too slow" and left out of its whole book, with the book's text changed and audio
/// bought again. Processor time stands still through all of that, and a pattern that
/// really runs away burns it at full rate.
///
/// Reading the thread's processor time is a call into the kernel, and a rule is asked
/// after every match (a chapter can have a hundred thousand), so it is read only when it
/// could matter: processor time never runs ahead of the wall clock, hence while less than
/// the budget has passed on the wall the budget is not spent, and that clock costs nothing
/// to read. Once it has passed, the processor time is read; if it is short of the budget,
/// the next reading waits until the wall clock has moved on by what is left.
///
/// Made and asked on one thread: the one that runs the whole of a rule's matching.
struct MatchingBudget {
    private let budget: Duration
    /// The thread's processor time when matching began, in nanoseconds; nil when the system
    /// does not tell it, and the wall clock is all there is.
    private let processorStart: UInt64?
    /// Before this the budget cannot be spent.
    private var earliestEnd: ContinuousClock.Instant

    /// - Parameter waiting: for tests, time that passed on the wall alone before matching
    ///   began, as if the thread had waited that long without running.
    init(_ budget: Duration, waiting: Duration = .zero) {
        self.budget = budget
        processorStart = Self.processorTime()
        earliestEnd = ContinuousClock.now.advanced(by: budget - waiting)
    }

    /// True once the thread has run for the budget since `init`.
    mutating func isSpent() -> Bool {
        let now = ContinuousClock.now
        guard now >= earliestEnd else { return false }
        guard let processorStart, let processorNow = Self.processorTime(), processorNow >= processorStart else {
            return true
        }
        let used = Duration.nanoseconds(Int64(clamping: processorNow - processorStart))
        guard used < budget else { return true }
        earliestEnd = now.advanced(by: budget - used)
        return false
    }

    /// The processor time the calling thread has used, in nanoseconds.
    private static func processorTime() -> UInt64? {
        let time = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        return time == 0 ? nil : time
    }
}

/// How a rule's matching in one text ended (`CompiledRule.matches`).
enum MatchingEnd: Sendable, Equatable {
    /// Every match was found.
    case finished
    /// A regex was still matching when its `MatchingBudget` was spent.
    case outOfTime
    /// The task was canceled, and the caller had asked to stop then.
    case cancelled
}

/// What ends a rule's matching before it has found every match.
struct MatchingLimit: Sendable {
    /// The time a regex rule may run (`MatchingBudget`); nil is no limit.
    var budget: Duration?
    /// Stop when the current task is canceled. Only for work that one caller alone waits
    /// for (the editor's count): a chapter made for everyone who asks is never given up.
    var stopsWhenCancelled = false
}
