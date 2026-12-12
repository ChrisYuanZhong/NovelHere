import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

// Shown chapters (decision 121): the stored chapter with the book's text replacements
// applied, made off the actor; what a change of the rules drops and announces; and the
// editor's match count.

/// A shown chapter with the hash of the stored text it was made from, as the library keeps
/// and hands it on inside itself.
struct ServedChapter: Sendable {
    var shown: ShownChapter
    /// `ChapterRecord.textHash`.
    var textHash: String
}

/// One chapter being replaced off the actor: the generation of its book's shown text it
/// started in (`BookLibrary.shownGeneration(ofBook:)`; its result holds only while that is
/// still the generation), and the requests that wait for it. It goes on only while somebody
/// waits: when the last one leaves (its task canceled), and when its generation ends, its
/// task is canceled, which stops the matching.
struct ShownFlight {
    let id: Int
    let generation: Int
    let task: Task<Void, Never>
    var waiters: [Int: CheckedContinuation<ShownFlightEnd, Never>] = [:]
}

/// How the wait for a `ShownFlight` ended for one request.
enum ShownFlightEnd: Sendable {
    case made(ServedChapter)
    /// The flight was given up (its generation ended): the chapter is made again.
    case givenUp
    /// The request's own task was canceled: it no longer waits.
    case left
}

/// How many chapters are replaced at once (`BookLibrary.concurrentReplacements`): the rest
/// wait their turn here, in the order they came.
///
/// A rule has no time limit (decision 121), so a pattern that backtracks without end keeps
/// its thread for as long as somebody waits for its chapter and the rules stay as they are.
/// The reader, playback and a download each ask for chapters of such a book, and every one
/// of them would hold a thread of Swift's pool, which has one per core: with all of them
/// taken nothing asynchronous runs any more, the library's actor and the rule change that
/// would end the matching included. The threads a runaway rule can hold are therefore
/// counted, and the others stay free. The slots are shared by every book, so a chapter
/// nobody waits for any more must give its slot back (`ShownFlight`): the reader that
/// closed a book held by such a rule would else keep every other book with a text rule
/// from opening.
actor ReplacementSlots {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ count: Int) {
        free = max(count, 1)
    }

    /// Returns once a slot is the caller's, who gives it back with `give`. A canceled
    /// caller waits too: those before it end at once when they were canceled with it.
    func take() async {
        if free > 0 {
            free -= 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func give() {
        if waiting.isEmpty {
            free += 1
        } else {
            waiting.removeFirst().resume()
        }
    }
}

extension BookLibrary {
    // MARK: - Serving

    /// One chapter as it is shown and read aloud (decision 121): the stored chapter with the
    /// book's enabled text rules applied, and the map between the two texts. For a book
    /// without text rules it is the stored content itself with the identity map, at no cost.
    ///
    /// The holder converts with the map it was given: what it persists or hands to another
    /// component is a stored offset, what it draws is a shown one. The chapter holds until a
    /// `BookTextChange.textChanged`, `.bookReplaced` or `.bookRemoved` names its book.
    ///
    /// Needs the user's rules: `.storage` when they cannot be loaded. It waits for the
    /// book's replacements without a limit; a caller that no longer wants the chapter
    /// cancels its task and gets `.replacementsUnfinished` (`servedChapter`).
    public func shownChapter(bookID: String, index: Int) async throws(BookTextError) -> ShownChapter {
        try await servedChapter(bookID: bookID, index: index, keeping: true).chapter.shown
    }

    /// The shown content of a chapter for `search`: made if need be, never kept, so that a
    /// search through the whole book leaves the chapters the reader holds where they are.
    func searchedChapter(bookID: String, index: Int) async throws(BookTextError) -> ChapterContent {
        try await servedChapter(bookID: bookID, index: index, keeping: false).chapter.shown.content
    }

    /// True while the chapter is being made under the book's text rules, or waits its turn
    /// to be: a request for it (`shownChapter`, `chapter`) returns when that is done. Rules
    /// have no time limit (decision 121), so this can last; the reader says so while it
    /// waits. False for a chapter that is not asked for (any more), is kept, or needs no
    /// replacing.
    public func isApplyingReplacements(bookID: String, index: Int) -> Bool {
        showing[ChapterKey(bookID: bookID, chapterIndex: index)] != nil
    }

    /// The shown chapter, and the generation of the book's shown text it is the chapter of
    /// (`shownGeneration(ofBook:)`): the caller that goes on to build from it checks that
    /// this is still the generation.
    ///
    /// The replacer never runs here (a chapter of a hundred thousand characters under ten
    /// regex rules would hold every chapter request of playback behind it, and a rule may
    /// run for as long as it likes): the stored content, the compiled rules and the
    /// generation are taken on the actor, the chapter is replaced in a task of its own that
    /// every request for it meanwhile waits for, and the result is used only if the
    /// generation is still the one it started in. Otherwise the book's rules or its stored
    /// text changed meanwhile: the task was canceled then (`dropShownText`), which stops
    /// its matching, and the chapter is made again under what holds now.
    ///
    /// Every enabled rule is applied in full, however long it takes (decision 121): the
    /// request waits. There are two ways out of a rule that does not end. Changing the
    /// rules, which never waits for a chapter. And no longer asking: a request whose task
    /// is canceled while it waits throws `.replacementsUnfinished` at once, and a chapter
    /// that no request waits for any more is given up, its matching stopped and its slot
    /// free for the other books (`ReplacementSlots`).
    ///
    /// `keeping`: keep a chapter that a rule changed (`shownChapters`). A chapter nothing
    /// matched in is the stored content and is not kept: making it again is one pass over
    /// its text.
    func servedChapter(
        bookID: String, index: Int, keeping: Bool
    ) async throws(BookTextError) -> (chapter: ServedChapter, generation: Int) {
        let key = ChapterKey(bookID: bookID, chapterIndex: index)
        while true {
            _ = try await currentRules()
            // From here to the wait for the flight nothing suspends: the rules and the
            // stored text are those of one generation.
            guard let rules = loadedRules else { continue }
            let generation = shownGeneration(ofBook: bookID)
            if let kept = shownChapters.value(for: key) { return (kept, generation) }
            let flightID: Int
            // A flight still listed is of this generation: the others went with theirs.
            if let current = showing[key] {
                flightID = current.id
            } else {
                let stored = try storedChapter(bookID: bookID, index: index)
                let textHash = stored.record.textHash
                let replacer = replacer(ofBook: bookID, rules: rules)
                // A book without text rules stops here.
                guard !replacer.isEmpty else {
                    return (ServedChapter(shown: ShownChapter(stored: stored.content), textHash: textHash), generation)
                }
                // Nobody waits for the answer: no matching is started for it.
                guard !Task.isCancelled else { throw .replacementsUnfinished }
                lastFlightID += 1
                flightID = lastFlightID
                let hold = beforeReplacing
                let slots = replacementSlots
                let task = Task.detached(priority: Task.currentPriority) { [weak self] in
                    await hold?(key)
                    await slots.take()
                    let shown = try? replacer.applyUnlessCancelled(to: stored.content)
                    await slots.give()
                    await self?.landed(shown.map { ServedChapter(shown: $0, textHash: textHash) }, flight: flightID, key: key)
                }
                showing[key] = ShownFlight(id: flightID, generation: generation, task: task)
            }
            switch await flightEnd(flightID, key: key) {
            case .left:
                throw .replacementsUnfinished
            case .givenUp:
                continue
            case .made(let chapter):
                // The generation may have ended between the landing and this turn.
                guard generation == shownGeneration(ofBook: bookID) else { continue }
                if keeping, !chapter.shown.offsets.isIdentity {
                    shownChapters.insert(chapter, for: key, cost: ShownChapterCost.bytes(of: chapter.shown))
                }
                return (chapter, generation)
            }
        }
    }

    /// Waits for the flight to land, to be given up, or for the caller's task to be
    /// canceled, whichever comes first. A waiter that leaves does not wait for the matching
    /// to stop; the last one to leave stops it.
    private func flightEnd(_ flightID: Int, key: ChapterKey) async -> ShownFlightEnd {
        lastWaiterID += 1
        let waiter = lastWaiterID
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard showing[key]?.id == flightID else {
                    continuation.resume(returning: .givenUp)
                    return
                }
                showing[key]?.waiters[waiter] = continuation
            }
        } onCancel: {
            // After the waiter is listed: the handler's turn on the actor comes after the
            // one that lists it, also when the task was canceled before it came here.
            Task { await self.leave(flightID, key: key, waiter: waiter) }
        }
    }

    /// The flight's task ended: its chapter goes to everyone waiting. Not for a flight
    /// given up meanwhile, whose waiters were told so.
    private func landed(_ chapter: ServedChapter?, flight flightID: Int, key: ChapterKey) {
        guard let flight = showing[key], flight.id == flightID else { return }
        showing[key] = nil
        for waiter in flight.waiters.values { waiter.resume(returning: chapter.map { .made($0) } ?? .givenUp) }
    }

    /// A waiter's task was canceled. The flight of a chapter nobody waits for any more is
    /// given up: canceled, which stops its matching and gives its slot back.
    private func leave(_ flightID: Int, key: ChapterKey, waiter: Int) {
        guard var flight = showing[key], flight.id == flightID,
              let continuation = flight.waiters.removeValue(forKey: waiter)
        else { return }
        continuation.resume(returning: .left)
        if flight.waiters.isEmpty {
            flight.task.cancel()
            showing[key] = nil
        } else {
            showing[key] = flight
        }
    }

    /// Counts every change of what the book's shown chapters are made from: its text rules,
    /// its stored text. A chapter replaced across one is given up and made again, never
    /// kept or served. A change of another book leaves it as it is.
    func shownGeneration(ofBook bookID: String) -> Int {
        shownGenerationOfAll + (shownGenerations[bookID] ?? 0)
    }

    /// For tests: `hold` is awaited, off the actor, before each chapter is replaced, for
    /// serving or for `matchCount`.
    func holdReplacements(_ hold: (@Sendable (ChapterKey) async -> Void)?) {
        beforeReplacing = hold
    }

    /// The book's compiled text rules, compiled once per load of the rules.
    private func replacer(ofBook bookID: String, rules: [ReplacementRule]) -> TextReplacer {
        if let replacer = replacers[bookID] { return replacer }
        let replacer = TextReplacer(rules: rules, bookID: bookID)
        replacers[bookID] = replacer
        return replacer
    }

    /// Forgets the shown and the prepared chapters of a book (nil: of every book) and starts
    /// a new generation of its shown text (`shownGeneration(ofBook:)`). The book's chapters
    /// being replaced now are given up, since no result of an earlier generation is used:
    /// their tasks are canceled, which stops the matching inside a regex as well
    /// (`TextReplacer.applyUnlessCancelled`), and whoever waits for one has it made again.
    /// This is what ends a rule that would not end by itself, once it is switched off,
    /// edited or removed (decision 121).
    ///
    /// The chapters of the other books go on: a rule may take long (there is no limit), and
    /// an import or a rule change of another book must not start such a chapter over.
    func dropShownText(ofBook bookID: String?) {
        if let bookID {
            shownGenerations[bookID, default: 0] += 1
        } else {
            shownGenerationOfAll += 1
        }
        for (key, flight) in showing where bookID == nil || key.bookID == bookID {
            flight.task.cancel()
            showing[key] = nil
            for waiter in flight.waiters.values { waiter.resume(returning: .givenUp) }
        }
        if let bookID {
            preparedChapters.removeAll { $0.bookID == bookID }
            shownChapters.removeAll { $0.bookID == bookID }
        } else {
            preparedChapters.removeAll { _ in true }
            shownChapters.removeAll { _ in true }
        }
    }

    // MARK: - Rule changes

    /// The replacement rules changed (the facade calls this after writing them). The library
    /// loads the new rules, works out what the change means for each book
    /// (`RuleDifference`), drops what it holds of the books it concerns and of no other, and
    /// announces it: `.textChanged` for a book whose text rules differ (its shown text, and
    /// so its sentences, may), `.rulesChanged` for one whose pronunciation rules alone do,
    /// for every book (nil) when the global rules differ. A change that leaves every book's
    /// rules in effect as they were (a disabled rule edited, a rule saved unchanged)
    /// announces nothing and drops nothing.
    ///
    /// Until the new rules are loaded, chapters are served under the old ones, with the
    /// chapters kept for them; then, in one turn on the actor, the rules are swapped, the
    /// books concerned are dropped and the changes are sent. When this returns, every
    /// chapter served is one of the new rules. Calls are applied one at a time in the order
    /// made, each with a load of its own.
    ///
    /// `bookID` is a hint only, used when the library has no rules to compare with (none
    /// were loaded yet, so no chapter was served): `.rulesChanged(bookID)` is sent, as
    /// always. When the new rules cannot be loaded, everything is dropped, `.textChanged(nil)`
    /// is sent, and chapters are `.storage` until a load succeeds. That load, by the next
    /// `rulesChanged` or by a chapter request, sends `.textChanged(nil)` again: whoever
    /// could not fetch its text meanwhile still holds, or failed on, the text of the rules
    /// before, and there is nothing to compare the new ones with (`rulesLost`).
    public func rulesChanged(bookID: String?) async {
        let previous = ruleChange
        pendingRuleChanges += 1
        let change = Task {
            await previous?.value
            await self.applyRuleChange(hint: bookID)
        }
        ruleChange = change
        await change.value
    }

    private func applyRuleChange(hint: String?) async {
        rulesGeneration += 1
        let new = try? await rules.replacementRules()
        // One turn from here: no request sees the new rules with chapters of the old ones.
        pendingRuleChanges -= 1
        if pendingRuleChanges == 0 { ruleChange = nil }
        let old = loadedRules
        loadedRules = new
        replacers = [:]
        guard let old else {
            if new != nil, rulesLost {
                announceRecoveredRules()
            } else {
                // Nothing was served under any rules, or (still no rules after a load that
                // lost them) everyone was told so. Dropping is for form's sake.
                dropShownText(ofBook: hint)
                broadcaster.yield(.rulesChanged(bookID: hint))
            }
            return
        }
        guard let new else {
            rulesLost = true
            dropShownText(ofBook: nil)
            broadcaster.yield(.textChanged(bookID: nil))
            return
        }
        for change in RuleDifference.changes(old: old, new: new) {
            switch change {
            case .textChanged(let bookID):
                dropShownText(ofBook: bookID)
            case .rulesChanged(let bookID):
                // The shown text stays, and so do the shown chapters kept; only the TTS
                // text of the prepared ones is stale.
                if let bookID {
                    preparedChapters.removeAll { $0.bookID == bookID }
                } else {
                    preparedChapters.removeAll { _ in true }
                }
            case .bookReplaced, .bookRemoved:
                break
            }
            broadcaster.yield(change)
        }
    }

    /// Rules were loaded again after a `rulesChanged` that could not load them
    /// (`rulesLost`). What that change did to each book's rules cannot be told any more,
    /// and readers may show, or have failed to fetch, text of the rules before it: every
    /// book's text counts as changed (decision 121). `loadedRules` are the new ones already.
    func announceRecoveredRules() {
        rulesLost = false
        dropShownText(ofBook: nil)
        broadcaster.yield(.textChanged(bookID: nil))
    }

    // MARK: - The rule editor

    /// How many times `rule` (as the editor holds it, saved or not) matches in one chapter
    /// of the book, for the editor's "N matches in this chapter" (decision 121).
    ///
    /// The count is taken in the text the rule would see: the stored chapter with the
    /// book's other enabled text rules that come before it applied. A rule not saved yet,
    /// and a pronunciation rule (which runs after every text rule), see the text under all
    /// of them. Off the actor, and not among the chapters replaced at once
    /// (`ReplacementSlots`): the count of a rule being put right must not wait behind the
    /// chapters that the rule as saved still holds up.
    ///
    /// There is no time limit: the answer comes when the matching is done. The count is
    /// given up when the caller's task is canceled (the editor cancels its question
    /// whenever the user types on, and when it closes): the work stops at the next place a
    /// regex reports, and no expression that is no longer asked about goes on matching
    /// beside the reader and playback. The answer is then 0, which the caller drops.
    ///
    /// 0 when the chapter or the rules cannot be read: there is nothing to match in.
    public func matchCount(of rule: ReplacementRule, bookID: String, chapterIndex: Int) async -> Int {
        guard !Task.isCancelled, let rules = try? await currentRules(),
              let stored = try? storedChapter(bookID: bookID, index: chapterIndex).content
        else { return 0 }
        let others = rules.filter { $0.id != rule.id }
        let before: [ReplacementRule]
        if rule.scope == .displayAndTTS, let own = rules.firstIndex(where: { $0.id == rule.id }) {
            before = Array(rules[..<own])
        } else {
            before = others
        }
        let replacer = TextReplacer(rules: before, bookID: bookID)
        let hold = beforeReplacing
        let key = ChapterKey(bookID: bookID, chapterIndex: chapterIndex)
        // A task of its own, as it must not run on the actor; canceled with the caller's.
        let counting = Task.detached(priority: Task.currentPriority) { () -> Int in
            await hold?(key)
            do throws(CancellationError) {
                let text = replacer.isEmpty ? stored.text : try replacer.applyUnlessCancelled(to: stored).content.text
                return try TextReplacer.matchCountUnlessCancelled(of: rule, in: text)
            } catch {
                return 0
            }
        }
        return await withTaskCancellationHandler {
            await counting.value
        } onCancel: {
            counting.cancel()
        }
    }
}
