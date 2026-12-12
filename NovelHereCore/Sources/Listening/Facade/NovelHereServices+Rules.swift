import AudioStore
import BookLibrary
import CoreModel
import Foundation
import ListeningShared
import Storage
import TTSPlanning

// Replacement rules (PLAN 6.10): the list, its edits, and what an edit costs in stored audio
// before it takes effect (PLAN 6.2: a piece becomes invalid when the TTS text of its
// sentences changes).
extension NovelHereServices {
    /// Every rule in the order they are applied: now and after every change.
    public func replacementRules() -> AsyncStream<[ReplacementRule]> {
        storage.lasting { [rules = database.replacementRules] in rules.observe() }
    }

    /// The rules of one book alone, in the order they are applied: now and after every
    /// change. What the book's Replacements page lists (decision 121): the rules for every
    /// book are not among them.
    public func replacementRules(bookID: String) -> AsyncStream<[ReplacementRule]> {
        storage.lasting { [rules = database.replacementRules] in rules.observe(ownedBy: bookID) }
    }

    /// How many times `rule`, as the editor holds it (saved or not), matches in one chapter
    /// of the book (`BookLibrary.matchCount`, decision 121): in the stored chapter with the
    /// book's other text rules that come before it applied. Nil when it was still matching
    /// after the library's time limit: the rule is too slow to use, and the editor does not
    /// save it. 0 for a rule that does not pass `ReplacementRule.validate()`.
    public func matchCount(of rule: ReplacementRule, bookID: String, chapterIndex: Int) async -> Int? {
        await library.matchCount(of: rule, bookID: bookID, chapterIndex: chapterIndex)
    }

    /// The text rules the library has left out of the book because they were still matching
    /// after its time limit in one of the book's chapters (`BookLibrary.stalledRules`,
    /// decision 121); the Replacements page marks them. They come back with the next change
    /// of the book's text rules. The library sends `BookTextChange.textChanged` for the book
    /// when the set grows.
    public func stalledRules(bookID: String) async -> Set<UUID> {
        await library.stalledRules(bookID: bookID)
    }

    /// What `commitRuleChange(change, discardingInvalidatedAudio: true)` would remove of the
    /// stored audio: over every chapter with stored audio whose TTS text the change alters,
    /// for every voice (`AudioStore.invalidationPreview`, summed). Changes nothing. A rule
    /// the pipeline would ignore is refused as the commit refuses it (`.invalidRule`).
    ///
    /// Reads every chapter with stored audio of the books the change concerns; the
    /// Replacements page does not call it (decision 121: a change applies at once and the
    /// old audio is kept).
    public func previewRuleChange(_ change: RuleChange) async throws(RuleChangeFailure) -> StoredAudioAmount {
        try Self.validate(change)
        let current = try await storedRules()
        return try await amount(of: try await changedChapters(from: current, to: change.applied(to: current)))
    }

    /// Saves the change and has the library serve the text under it before returning: the
    /// shown text for a text rule, the TTS text for a pronunciation (the reader, the
    /// scheduler and the coordinator follow `BookLibrary.changes()`).
    ///
    /// - `discardingInvalidatedAudio` false ("保留旧音频"), the default: every stored piece
    ///   stays as it is, nothing is priced (no chapter is read: one commit per switch on the
    ///   Replacements page, decision 121), and `.nothing` is returned. The sentences the
    ///   change alters are bought again under the new TTS text as they are listened to; the
    ///   old audio is valid again if the change is undone, and retention evicts it in time.
    /// - true: the pieces `previewRuleChange` names are removed, rows and files
    ///   (`AudioStore.removeInvalidated`), after the change is saved, and their amount is
    ///   returned. A removal that fails throws `.audioStore` with the change saved.
    @discardableResult
    public func commitRuleChange(
        _ change: RuleChange, discardingInvalidatedAudio: Bool = false
    ) async throws(RuleChangeFailure) -> StoredAudioAmount {
        try Self.validate(change)
        let current = try await storedRules()
        let proposed = change.applied(to: current)
        // Priced before the write: the library must still serve what the pieces were made of.
        let changed = discardingInvalidatedAudio ? try await changedChapters(from: current, to: proposed) : []
        let invalidated = try await amount(of: changed)
        do throws(StorageError) {
            switch change {
            case .save(let rule): try await database.replacementRules.save(rule)
            case .remove(let id): try await database.replacementRules.remove(id: id)
            case .reorder(let ids): try await database.replacementRules.reorder(ids)
            }
        } catch {
            throw .storage(error)
        }
        await push(proposed)
        guard discardingInvalidatedAudio else { return .nothing }
        do throws(AudioStoreError) {
            for chapter in changed {
                try await audioStore.removeInvalidated(
                    bookID: chapter.key.bookID, chapterIndex: chapter.key.chapterIndex, current: chapter.current,
                    proposed: chapter.proposed)
            }
        } catch {
            throw .audioStore(error)
        }
        return invalidated
    }

    /// Refuses a rule to save that the pipeline would ignore.
    private nonisolated static func validate(_ change: RuleChange) throws(RuleChangeFailure) {
        guard case .save(let rule) = change else { return }
        do throws(ReplacementRule.ValidationError) {
            try rule.validate()
        } catch {
            throw .invalidRule(error)
        }
    }

    /// Tells the library the rules changed (`BookLibrary.rulesChanged`), unless `rules` are
    /// what it was told about last. The facade's commits and the observation of the table
    /// both come here, in order (`pushes`): one change is passed on once, and a commit
    /// returns after the library has heard of it.
    func push(_ rules: [ReplacementRule]) async {
        let library = library
        await pushes.run { [weak self] in
            guard let self, await self.takeRules(rules) else { return }
            await library.rulesChanged(bookID: nil)
        }
    }

    /// True when `rules` differ from those pushed last, which they now are.
    private func takeRules(_ rules: [ReplacementRule]) -> Bool {
        guard rules != pushedRules else { return false }
        pushedRules = rules
        return true
    }

    // MARK: - Cost

    private func storedRules() async throws(RuleChangeFailure) -> [ReplacementRule] {
        do throws(StorageError) {
            return try await database.replacementRules.all()
        } catch {
            throw .storage(error)
        }
    }

    /// The chapters with stored audio whose sentences `proposed` changes, with their
    /// sentences under `current` and under `proposed`. A book whose rules (global and its
    /// own, as `TextReplacer` and `PreparedChapter.pipeline` take them) are the same under
    /// both is passed over unread, and so is a chapter whose text cannot be served (its
    /// audio cannot be played either). Each side is prepared from the STORED chapter
    /// (`BookLibrary.storedContent`) under its own rules, text replacements first and then
    /// the pronunciations, as the library prepares it (decision 121): the library's shown
    /// chapter already has the text rules in effect applied, and applying them to it again
    /// would price another text. The rules the library has left out of the book as too slow
    /// are left out of both sides.
    private func changedChapters(
        from current: [ReplacementRule], to proposed: [ReplacementRule]
    ) async throws(RuleChangeFailure) -> [ChangedChapter] {
        let chapters: [StoredChapter]
        do throws(AudioStoreError) {
            chapters = try await audioStore.chaptersWithAudio()
        } catch {
            throw .audioStore(error)
        }
        var changed: [ChangedChapter] = []
        var stalled: [String: Set<UUID>] = [:]
        for chapter in chapters {
            let bookID = chapter.bookID
            let rules = (current: Self.rules(current, of: bookID), proposed: Self.rules(proposed, of: bookID))
            guard rules.current != rules.proposed,
                  let content = try? await library.storedContent(bookID: bookID, index: chapter.chapterIndex)
            else { continue }
            let skipped: Set<UUID>
            if let known = stalled[bookID] {
                skipped = known
            } else {
                skipped = await library.stalledRules(bookID: bookID)
                stalled[bookID] = skipped
            }
            guard let sentences = await Self.changedSentences(
                of: content, bookID: bookID, from: rules.current, to: rules.proposed, skipping: skipped)
            else { continue }
            changed.append(ChangedChapter(
                key: ChapterKey(bookID: bookID, chapterIndex: chapter.chapterIndex), current: sentences.current,
                proposed: sentences.proposed))
        }
        return changed
    }

    /// The rules that can apply to a book's chapters: the global ones and its own.
    private static func rules(_ rules: [ReplacementRule], of bookID: String) -> [ReplacementRule] {
        rules.filter { $0.bookID == nil || $0.bookID == bookID }
    }

    /// The chapter's sentences under both lists of rules; nil when they are the same. Off
    /// the main actor: replacing, splitting a chapter and running the pipeline take
    /// milliseconds, and a library may have hundreds of chapters with audio. A text rule
    /// gets the time the library gives it (`BookLibrary.defaultReplacementBudget`): one
    /// still matching after it is left out of that side, as the library would leave it out.
    @concurrent
    private nonisolated static func changedSentences(
        of content: ChapterContent, bookID: String, from current: [ReplacementRule], to proposed: [ReplacementRule],
        skipping: Set<UUID>
    ) async -> (current: [TTSSentence], proposed: [TTSSentence])? {
        let before = sentences(of: content, bookID: bookID, rules: current, skipping: skipping)
        let after = sentences(of: content, bookID: bookID, rules: proposed, skipping: skipping)
        return before == after ? nil : (before, after)
    }

    /// `PreparedChapter.preparedSentences(ofStored:rules:bookID:)` with the library's time
    /// limit for a text rule and the rules it has left out.
    private nonisolated static func sentences(
        of content: ChapterContent, bookID: String, rules: [ReplacementRule], skipping: Set<UUID>
    ) -> [TTSSentence] {
        let shown = TextReplacer(rules: rules, bookID: bookID)
            .apply(to: content, skipping: skipping, budget: BookLibrary.defaultReplacementBudget).chapter
        return PreparedChapter.preparedSentences(
            of: shown.content, pipeline: PreparedChapter.pipeline(rules: rules, bookID: bookID), offsets: shown.offsets)
    }

    /// `AudioStore.invalidationPreview` of every chapter, summed.
    private func amount(of changed: [ChangedChapter]) async throws(RuleChangeFailure) -> StoredAudioAmount {
        var total = StoredAudioAmount.nothing
        do throws(AudioStoreError) {
            for chapter in changed {
                total.add(try await audioStore.invalidationPreview(
                    bookID: chapter.key.bookID, chapterIndex: chapter.key.chapterIndex, current: chapter.current,
                    proposed: chapter.proposed))
            }
        } catch {
            throw .audioStore(error)
        }
        return total
    }
}

/// A chapter whose sentences a rule change alters.
private struct ChangedChapter {
    let key: ChapterKey
    let current: [TTSSentence]
    let proposed: [TTSSentence]
}
