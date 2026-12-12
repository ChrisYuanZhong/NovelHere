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

/// One chapter being replaced off the actor, and the `BookLibrary.shownGeneration` it
/// started in: its result holds only while that is still the generation.
struct ShownFlight: Sendable {
    var generation: Int
    var task: Task<(chapter: ServedChapter, stalled: Set<UUID>), Never>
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
    /// Needs the user's rules: `.storage` when they cannot be loaded.
    public func shownChapter(bookID: String, index: Int) async throws(BookTextError) -> ShownChapter {
        try await servedChapter(bookID: bookID, index: index, keeping: true).chapter.shown
    }

    /// The shown content of a chapter for `search`: made if need be, never kept, so that a
    /// search through the whole book leaves the chapters the reader holds where they are.
    func searchedChapter(bookID: String, index: Int) async throws(BookTextError) -> ChapterContent {
        try await servedChapter(bookID: bookID, index: index, keeping: false).chapter.shown.content
    }

    /// The text rules the library left out of a book because they had run for
    /// `replacementBudget` in one of its chapters and were still matching. They stay out of
    /// every chapter of the book until the book's text rules change, across launches too
    /// (`StalledRulesFile`); the rules list marks them. Empty when the rules cannot be
    /// loaded: no chapter is served then.
    public func stalledRules(bookID: String) async -> Set<UUID> {
        _ = try? await currentRules()
        guard let rules = loadedRules, !replacer(ofBook: bookID, rules: rules).isEmpty else { return [] }
        return leftOutRules(ofBook: bookID, rules: rules)
    }

    /// The shown chapter, and the `shownGeneration` it is the chapter of: the caller that
    /// goes on to build from it checks that this is still the generation.
    ///
    /// The replacer never runs here (a chapter of a hundred thousand characters under ten
    /// regex rules would hold every chapter request of playback behind it): the stored
    /// content, the compiled rules and the generation are taken on the actor, the chapter is
    /// replaced in a task of its own that every request for it meanwhile waits for, and the
    /// result is used only if the generation is still the one it started in. Otherwise the
    /// rules, the rules left out or the stored text changed meanwhile, and it is made again.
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
            // From here to the flight's start nothing suspends: the rules, the rules left
            // out and the stored text are those of one generation.
            guard let rules = loadedRules else { continue }
            if let kept = shownChapters.value(for: key) { return (kept, shownGeneration) }
            let flight: ShownFlight
            if let current = showing[key], current.generation == shownGeneration {
                flight = current
            } else {
                let stored = try storedChapter(bookID: bookID, index: index)
                let unchanged = ServedChapter(shown: ShownChapter(stored: stored.content), textHash: stored.record.textHash)
                let replacer = replacer(ofBook: bookID, rules: rules)
                // A book without text rules stops here, before anything is asked of its
                // directory.
                guard !replacer.isEmpty else { return (unchanged, shownGeneration) }
                let skipped = leftOutRules(ofBook: bookID, rules: rules)
                guard replacer.ruleIDs.contains(where: { !skipped.contains($0) }) else {
                    return (unchanged, shownGeneration)
                }
                let budget = replacementBudget
                let hold = beforeReplacing
                flight = ShownFlight(
                    generation: shownGeneration,
                    task: Task.detached(priority: Task.currentPriority) {
                        await hold?(key)
                        let result = replacer.apply(to: stored.content, skipping: skipped, budget: budget)
                        return (ServedChapter(shown: result.chapter, textHash: unchanged.textHash), result.stalled)
                    })
                showing[key] = flight
            }
            let result = await flight.task.value
            if showing[key]?.task == flight.task { showing[key] = nil }
            guard flight.generation == shownGeneration else { continue }
            if !result.stalled.isEmpty {
                // The chapter was made without the rules that ran out of time, which is how
                // every chapter of the book is made from now on: it holds in the generation
                // the stall starts.
                leaveOut(result.stalled, ofBook: bookID)
            }
            if keeping, !result.chapter.shown.offsets.isIdentity {
                shownChapters.insert(result.chapter, for: key, cost: ShownChapterCost.bytes(of: result.chapter.shown))
            }
            return (result.chapter, shownGeneration)
        }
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

    /// Rules that ran out of time in one chapter of the book are left out of all of it: the
    /// chapters made with them are dropped and `.textChanged` is sent once for the stall,
    /// so that the reader and the listening layer fetch the book's chapters again and the
    /// rules list marks the rules. Without this the text of a chapter would depend on which
    /// chapter was made first, and other text means audio bought again. Written to the
    /// book's `StalledRulesFile` for the launches to come, for the same reason.
    private func leaveOut(_ rules: Set<UUID>, ofBook bookID: String) {
        let leftOut = (stalled[bookID] ?? []).union(rules)
        stalled[bookID] = leftOut
        if let loadedRules, BookFiles.isPlainName(bookID) {
            StalledRulesFile(
                stalled: leftOut.sorted { $0.uuidString < $1.uuidString },
                textRules: StalledRulesFile.textRules(of: loadedRules, bookID: bookID)
            ).write(in: layout.directory(ofBook: bookID))
        }
        dropShownText(ofBook: bookID)
        broadcaster.yield(.textChanged(bookID: bookID))
    }

    /// The rules left out of a book whose text rules, among `rules` (every rule, as
    /// loaded), are not empty. The first time since the launch they come from the book's
    /// `StalledRulesFile`, which counts only if it was written under the text rules the
    /// book has now and is removed otherwise: the rules it names are tried again
    /// (decision 121).
    ///
    /// This is asked before the first chapter of the book is replaced, so what the file
    /// brings is in effect from the first chapter served and nothing needs to be announced.
    private func leftOutRules(ofBook bookID: String, rules: [ReplacementRule]) -> Set<UUID> {
        if let known = stalled[bookID] { return known }
        var leftOut: Set<UUID> = []
        if BookFiles.isPlainName(bookID) {
            let directory = layout.directory(ofBook: bookID)
            if let file = StalledRulesFile.read(in: directory) {
                if file.textRules == StalledRulesFile.textRules(of: rules, bookID: bookID) {
                    leftOut = Set(file.stalled)
                } else {
                    StalledRulesFile.remove(in: directory)
                }
            }
        }
        stalled[bookID] = leftOut
        return leftOut
    }

    /// The rules left out of a book (nil: of every book) are tried again: its text rules
    /// differ. A book not asked about since the launch keeps its file, which no longer
    /// counts once it is read (`leftOutRules`).
    private func forgetLeftOutRules(ofBook bookID: String?) {
        if let bookID {
            if BookFiles.isPlainName(bookID) { StalledRulesFile.remove(in: layout.directory(ofBook: bookID)) }
            stalled[bookID] = nil
        } else {
            for (bookID, rules) in stalled where !rules.isEmpty && BookFiles.isPlainName(bookID) {
                StalledRulesFile.remove(in: layout.directory(ofBook: bookID))
            }
            stalled = [:]
        }
    }

    /// Forgets the shown and the prepared chapters of a book (nil: of every book) and starts
    /// a new `shownGeneration`, so that chapters being replaced now are made again.
    func dropShownText(ofBook bookID: String?) {
        shownGeneration += 1
        if let bookID {
            preparedChapters.removeAll { $0.bookID == bookID }
            shownChapters.removeAll { $0.bookID == bookID }
            showing = showing.filter { $0.key.bookID != bookID }
        } else {
            preparedChapters.removeAll { _ in true }
            shownChapters.removeAll { _ in true }
            showing = [:]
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
            // What is left out is asked of each book's file again when rules are back.
            rulesLost = true
            dropShownText(ofBook: nil)
            stalled = [:]
            broadcaster.yield(.textChanged(bookID: nil))
            return
        }
        for change in RuleDifference.changes(old: old, new: new) {
            switch change {
            case .textChanged(let bookID):
                dropShownText(ofBook: bookID)
                // A rule that was too slow is tried again once the book's text rules differ.
                forgetLeftOutRules(ofBook: bookID)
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
        stalled = [:]
        broadcaster.yield(.textChanged(bookID: nil))
    }

    // MARK: - The rule editor

    /// How many times `rule` (as the editor holds it, saved or not) matches in one chapter
    /// of the book, for the editor's "N matches in this chapter" (decision 121). Nil when a
    /// regex was still matching after `replacementBudget`: the rule is too slow to use.
    ///
    /// The count is taken in the text the rule would see: the stored chapter with the
    /// book's other enabled text rules that come before it applied. A rule not saved yet,
    /// and a pronunciation rule (which runs after every text rule), see the text under all
    /// of them. Rules left out of the book as too slow are left out here too. Off the actor.
    ///
    /// The count is given up when the caller's task is canceled (the editor cancels its
    /// question whenever the user types on): the work stops at the next place a regex
    /// reports, and no expression that is no longer asked about goes on matching beside
    /// the reader and playback. The answer is then 0, which the caller drops.
    ///
    /// 0 when the chapter or the rules cannot be read: there is nothing to match in.
    public func matchCount(of rule: ReplacementRule, bookID: String, chapterIndex: Int) async -> Int? {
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
        let skipped = replacer.isEmpty ? [] : leftOutRules(ofBook: bookID, rules: rules)
        let budget = replacementBudget
        let hold = beforeReplacing
        let key = ChapterKey(bookID: bookID, chapterIndex: chapterIndex)
        // A task of its own, as it must not run on the actor; canceled with the caller's.
        let counting = Task.detached(priority: Task.currentPriority) { () -> Int? in
            await hold?(key)
            do throws(CancellationError) {
                let text = replacer.isEmpty
                    ? stored.text
                    : try replacer.applyUnlessCancelled(to: stored, skipping: skipped, budget: budget).chapter.content.text
                return try TextReplacer.matchCountUnlessCancelled(of: rule, in: text, budget: budget)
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
