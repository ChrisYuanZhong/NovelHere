import ListeningShared
import Synchronization

/// How many chapters are replaced at once (`BookLibrary.concurrentReplacements`), and whose
/// turn it is: the rest wait here.
///
/// A rule has no time limit (decision 121), so a pattern that backtracks without end keeps
/// its thread for as long as somebody waits for its chapter and the rules stay as they are.
/// The reader, playback and a download each ask for chapters of such a book, and every one
/// of them would hold a thread of Swift's pool, which has one per core: with all of them
/// taken nothing asynchronous runs any more, the library's actor and the rule change that
/// would end the matching included. The threads a runaway rule can hold are therefore
/// counted, and the others stay free: at no time do more turns run than there are slots (a
/// slot asked back is only given on when its matching has stopped).
///
/// The slots are shared by every book, and a slot may be held for good. So that this is
/// only ever the trouble of the book whose rule it is, the slots know who waits for each
/// chapter (`ChapterUrgency`, the most urgent of its requests) and which book it is of, and
/// a slot can be asked back: the matching is stopped, the slot goes to the chapter that
/// needed it, and the one that gave way takes its place at the end of the queue and is made
/// from the start when its turn comes again. Its requests keep waiting; for them nothing
/// failed. Three rules decide, and they are all the fairness there is:
///
/// 1. **Urgency.** While a chapter waits for a slot, no slot is held by a chapter of lower
///    urgency: the least urgent holder gives way at once. A download or a plan never keeps
///    the reader's page or playback waiting, whatever the count of slots, one included.
///    The one exception is rule 3.
/// 2. **Books.** While a chapter of a book waits, no other book holds two slots more than
///    that book does with chapters of that urgency or lower: the book with more gives one
///    up.
/// 3. **No book has them all.** With two slots or more, no book holds every slot while a
///    chapter of another book waits, however urgent the one's chapters and however little
///    the other's: the book gives one up, and does not get the last slot, nor take it back
///    for a more urgent chapter, while the other book wants it. A reader open on a book
///    whose rule never ends would else keep another book's planning and download waiting
///    for as long as it stays open, as the download did the reader before there was
///    rule 1. The price: next to another book's download, a book has one slot fewer for
///    its own chapters while that download's chapter is being made, which is milliseconds
///    unless the download's rule is the one that never ends.
///
/// A free slot goes to the most urgent chapter waiting, among those to the book that holds
/// the fewest, among those to the one that waited longest; but not to a book that would
/// then hold them all while another book waits (rule 3).
///
/// What the rules do not give, and why. With a single slot, a chapter does not take it from
/// a chapter of another book that is as urgent or more: the two could not be told apart (a
/// rule that never ends from one that takes long), and whichever were stopped for the other
/// would lose its work, by turns, without either ending; only a time limit would settle it,
/// and rules have none. Likewise when as many books as there are slots each hold one with a
/// rule that never ends. And a chapter that gave way needs one stretch as long as its rules
/// take, without a more urgent chapter finding every slot held, or another book finding
/// them all held by this one: requests that are made in milliseconds leave it that, a book
/// whose more urgent chapters never end does not.
///
/// A chapter nobody waits for any more must give its slot back (`ChapterFlight`): the
/// reader that closed a book held by such a rule would else keep it.
///
/// A chapter prepared under a regex pronunciation rule takes a slot in the same way
/// (`BookLibrary.chapter`): such a rule may not end either. Those are slots of their own
/// (`BookLibrary.preparationSlots`), so that the chapters listening waits for never hold
/// the ones the reader's page needs.
final class ReplacementSlots: Sendable {
    fileprivate struct Claim {
        var bookID: String
        var urgency: ChapterUrgency
        /// Its task was canceled: it takes no slot any more.
        var isAbandoned = false
    }

    fileprivate struct Waiting {
        var claim: Int
        /// The place in the queue: of the last time it came to wait.
        var order: Int
        var continuation: CheckedContinuation<Bool, Never>
    }

    fileprivate struct Holder {
        /// When it was given the slot, among all grants.
        var order: Int
        /// Stops the matching of the turn; nil until the turn has begun.
        var stop: (@Sendable () -> Void)?
        /// The slot was asked back: the turn is stopping, and gives it on when it has.
        var isAskedBack = false
    }

    fileprivate struct State {
        var free: Int
        var claims: [Int: Claim] = [:]
        var queue: [Waiting] = []
        var holders: [Int: Holder] = [:]
        var lastClaim = 0
        var lastOrder = 0
    }

    /// What a change of the state leaves to do outside the lock.
    fileprivate struct Effects: Sendable {
        var granted: [CheckedContinuation<Bool, Never>] = []
        var refused: [CheckedContinuation<Bool, Never>] = []
        var stops: [@Sendable () -> Void] = []

        func perform() {
            for continuation in granted { continuation.resume(returning: true) }
            for continuation in refused { continuation.resume(returning: false) }
            for stop in stops { stop() }
        }
    }

    private let state: Mutex<State>

    init(_ count: Int) {
        state = Mutex(State(free: max(count, 1)))
    }

    // MARK: - Claims

    /// A chapter of `bookID` that may come to need a slot, and how urgent its requests are
    /// now. The number names it in every other call; `retire` forgets it.
    func claim(bookID: String, urgency: ChapterUrgency) -> Int {
        state.withLock { state in
            state.lastClaim += 1
            state.claims[state.lastClaim] = Claim(bookID: bookID, urgency: urgency)
            return state.lastClaim
        }
    }

    /// The most urgent request for the chapter is now of `urgency`: somebody more urgent
    /// came to wait for it, or left. Holding or waiting, the chapter counts as that from
    /// now on.
    func setUrgency(_ urgency: ChapterUrgency, of claim: Int) {
        state.withLock { state -> Effects in
            guard state.claims[claim] != nil, state.claims[claim]?.urgency != urgency else { return Effects() }
            state.claims[claim]?.urgency = urgency
            return Effects(stops: state.askBack())
        }.perform()
    }

    /// The chapter is done with, made or not. Called when it holds no slot.
    func retire(_ claim: Int) {
        state.withLock { state -> Effects in
            state.claims[claim] = nil
            guard let waiting = state.queue.firstIndex(where: { $0.claim == claim }) else { return Effects() }
            return Effects(refused: [state.queue.remove(at: waiting).continuation])
        }.perform()
    }

    // MARK: - Turns

    /// Runs `work` in a slot and returns what it made. `work` reads its task's cancellation
    /// and returns nil when it was stopped: by the caller's task being canceled (nil is
    /// returned here too), or because the slot was asked back, and then the claim waits for
    /// a slot again, behind the others, and `work` is run from the start. Each run is a
    /// task of its own at `priority`.
    func run<Value: Sendable>(
        _ claim: Int, priority: TaskPriority?, _ work: @escaping @Sendable () -> Value?
    ) async -> Value? {
        while await take(claim) {
            let turn = Task.detached(priority: priority, operation: work)
            began(claim) { turn.cancel() }
            let value = await withTaskCancellationHandler {
                await turn.value
            } onCancel: {
                turn.cancel()
            }
            // Only now: the turn's thread is free, so the slot may go to another.
            let wasAskedBack = give(claim)
            if let value { return value }
            guard wasAskedBack, !Task.isCancelled else { return nil }
        }
        return nil
    }

    /// Returns true once a slot is the claim's, which gives it back with `give`; false
    /// when the caller's task is canceled first, or was already.
    func take(_ claim: Int) async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                state.withLock { $0.enqueue(claim, continuation) }.perform()
            }
        } onCancel: {
            state.withLock { state -> Effects in
                state.claims[claim]?.isAbandoned = true
                guard let waiting = state.queue.firstIndex(where: { $0.claim == claim }) else { return Effects() }
                return Effects(refused: [state.queue.remove(at: waiting).continuation])
            }.perform()
        }
    }

    /// The turn of a claim that holds a slot has begun, and `stop` stops its matching.
    /// Called at once when the slot was asked back before.
    func began(_ claim: Int, stop: @escaping @Sendable () -> Void) {
        let isAskedBack = state.withLock { state -> Bool in
            state.holders[claim]?.stop = stop
            return state.holders[claim]?.isAskedBack ?? false
        }
        if isAskedBack { stop() }
    }

    /// Gives the claim's slot back, to whoever is next. True when it had been asked back.
    @discardableResult
    func give(_ claim: Int) -> Bool {
        var wasAskedBack = false
        state.withLock { state -> Effects in
            guard let holder = state.holders.removeValue(forKey: claim) else { return Effects() }
            wasAskedBack = holder.isAskedBack
            state.free += 1
            var effects = Effects(granted: state.grant())
            effects.stops = state.askBack()
            return effects
        }.perform()
        return wasAskedBack
    }

    // MARK: - For tests

    /// How many slots are held, and how many claims wait for one.
    var load: (held: Int, waiting: Int) {
        state.withLock { ($0.holders.count, $0.queue.count) }
    }

    /// The book of each chapter that holds a slot, in order: who has the slots, which the
    /// counts do not say (a slot asked back is its holder's until the turn has stopped).
    var heldBooks: [String] {
        state.withLock { state in state.holders.keys.compactMap { state.claims[$0]?.bookID }.sorted() }
    }
}

extension ReplacementSlots.State {
    fileprivate typealias Effects = ReplacementSlots.Effects

    fileprivate mutating func enqueue(_ claim: Int, _ continuation: CheckedContinuation<Bool, Never>) -> Effects {
        guard let known = claims[claim], !known.isAbandoned, holders[claim] == nil else {
            return Effects(refused: [continuation])
        }
        lastOrder += 1
        queue.append(ReplacementSlots.Waiting(claim: claim, order: lastOrder, continuation: continuation))
        var effects = Effects(granted: grant())
        effects.stops = askBack()
        return effects
    }

    /// The slots each book holds and keeps (one asked back is on its way to another).
    private func keptSlots() -> [String: Int] {
        var kept: [String: Int] = [:]
        for (claim, holder) in holders where !holder.isAskedBack {
            if let bookID = claims[claim]?.bookID { kept[bookID, default: 0] += 1 }
        }
        return kept
    }

    /// Which of `waiting` has the next free slot, when the books keep `kept`: the most
    /// urgent, among them the book that holds the fewest, among those the one that waited
    /// longest. Behind all of them, a chapter whose book would then hold every one of the
    /// `total` slots while another book waits (rule 3): given the slot, it would be asked
    /// to give it back at once.
    private func next(among waiting: [ReplacementSlots.Waiting], kept: [String: Int], total: Int) -> Int? {
        let books = Set(waiting.compactMap { claims[$0.claim]?.bookID })
        func rank(_ waiting: ReplacementSlots.Waiting) -> (Int, Int, Int, Int) {
            let claim = claims[waiting.claim]
            let held = kept[claim?.bookID ?? ""] ?? 0
            let wouldHoldAll = total >= 2 && held + 1 == total && books.count > 1
            return (wouldHoldAll ? 1 : 0, -(claim?.urgency.rawValue ?? 0), held, waiting.order)
        }
        return waiting.indices.min { rank(waiting[$0]) < rank(waiting[$1]) }
    }

    /// Gives the free slots to those waiting, in the order of `next`.
    fileprivate mutating func grant() -> [CheckedContinuation<Bool, Never>] {
        var granted: [CheckedContinuation<Bool, Never>] = []
        let total = free + holders.count
        while free > 0, let next = next(among: queue, kept: keptSlots(), total: total) {
            let waiting = queue.remove(at: next)
            free -= 1
            lastOrder += 1
            holders[waiting.claim] = ReplacementSlots.Holder(order: lastOrder)
            granted.append(waiting.continuation)
        }
        return granted
    }

    /// Asks slots back for the claims that wait and may not be kept waiting by those that
    /// hold (the three rules of `ReplacementSlots`). Returns what stops the turns asked;
    /// each gives its slot on when it has stopped (`give`), and this is looked at again.
    fileprivate mutating func askBack() -> [@Sendable () -> Void] {
        guard free == 0, !queue.isEmpty else { return [] }
        let total = holders.count
        var kept = keptSlots()
        var waiting = queue
        // The slots asked back before go to whom `grant` will give them, one by one.
        for _ in 0..<holders.values.count(where: \.isAskedBack) {
            guard let next = next(among: waiting, kept: kept, total: total) else { break }
            if let bookID = claims[waiting.remove(at: next).claim]?.bookID { kept[bookID, default: 0] += 1 }
        }
        var stops: [@Sendable () -> Void] = []
        waiting.sort { first, second in
            let urgencies = (claims[first.claim]?.urgency ?? .background, claims[second.claim]?.urgency ?? .background)
            return urgencies.0 == urgencies.1 ? first.order < second.order : urgencies.0 > urgencies.1
        }
        for waiting in waiting {
            guard let claim = claims[waiting.claim] else { continue }
            let own = kept[claim.bookID] ?? 0
            // Who gives way: the least urgent, of the book that holds the most, and of
            // its chapters the one that began last, which loses the least.
            var victim: (claim: Int, rank: (Int, Int, Int))?
            for (held, holder) in holders where !holder.isAskedBack {
                guard let other = claims[held] else { continue }
                let isOtherBook = other.bookID != claim.bookID
                let theirs = kept[other.bookID] ?? 0
                // Rule 3, both ways: a book that keeps every slot gives one to any other
                // book, and the one slot that is not this chapter's book's stays where it
                // is, whatever the urgencies (taken, it would be asked back for its book,
                // and the two would stop each other by turns).
                let holdsAll = isOtherBook && total >= 2 && theirs == total
                let isLastOfOthers = isOtherBook && total >= 2 && own == total - 1
                let isLessUrgent = other.urgency < claim.urgency && !isLastOfOthers
                let holdsTooMany = other.urgency == claim.urgency && isOtherBook && theirs >= own + 2
                guard isLessUrgent || holdsTooMany || holdsAll else { continue }
                let rank = (other.urgency.rawValue, -theirs, -holder.order)
                if victim == nil || rank < victim!.rank { victim = (held, rank) }
            }
            guard let victim, let other = claims[victim.claim] else { continue }
            holders[victim.claim]?.isAskedBack = true
            if let stop = holders[victim.claim]?.stop { stops.append(stop) }
            kept[other.bookID, default: 0] -= 1
            kept[claim.bookID, default: 0] += 1
        }
        return stops
    }
}
