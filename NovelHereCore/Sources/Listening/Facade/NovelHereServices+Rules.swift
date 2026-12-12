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

    /// What `commitRuleChange(change)` would make unusable of the stored audio: over every
    /// chapter with stored audio whose TTS text the change alters, for every voice
    /// (`AudioStore.invalidationPreview`, summed). Changes nothing. The rules screen shows it
    /// before the change takes effect and offers to keep the old audio (PLAN 6.2).
    public func previewRuleChange(_ change: RuleChange) async throws(RuleChangeFailure) -> StoredAudioAmount {
        let current = try await storedRules()
        return try await amount(of: try await changedChapters(from: current, to: change.applied(to: current)))
    }

    /// Saves the change and has the library prepare TTS text again before returning (the
    /// scheduler and the coordinator follow it). Returns what `previewRuleChange` returned.
    ///
    /// - `discardingInvalidatedAudio` false ("保留旧音频"): every stored piece stays as it is.
    ///   Its sentences are bought again under the new TTS text as they are listened to; the
    ///   old audio is valid again if the change is undone, and retention evicts it in time.
    /// - true: the pieces the preview named are removed, rows and files
    ///   (`AudioStore.removeInvalidated`), after the change is saved. A removal that fails
    ///   throws `.audioStore` with the change saved.
    @discardableResult
    public func commitRuleChange(
        _ change: RuleChange, discardingInvalidatedAudio: Bool = false
    ) async throws(RuleChangeFailure) -> StoredAudioAmount {
        if case .save(let rule) = change {
            do throws(ReplacementRule.ValidationError) {
                try rule.validate()
            } catch {
                throw .invalidRule(error)
            }
        }
        let current = try await storedRules()
        let proposed = change.applied(to: current)
        let changed = try await changedChapters(from: current, to: proposed)
        let invalidated = try await amount(of: changed)
        do throws(StorageError) {
            switch change {
            case .save(let rule): try await database.replacementRules.save(rule)
            case .remove(let id): try await database.replacementRules.remove(id: id)
            }
        } catch {
            throw .storage(error)
        }
        await push(proposed)
        guard discardingInvalidatedAudio else { return invalidated }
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
    /// own, as `PreparedChapter.pipeline` takes them) are the same under both is passed
    /// over unread, and so is a chapter whose text cannot be served (its audio cannot be
    /// played either).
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
        for chapter in chapters {
            let bookID = chapter.bookID
            let rules = (current: Self.rules(current, of: bookID), proposed: Self.rules(proposed, of: bookID))
            guard rules.current != rules.proposed,
                  let content = try? await library.displayChapter(bookID: bookID, index: chapter.chapterIndex),
                  let sentences = await Self.changedSentences(
                      of: content, bookID: bookID, from: rules.current, to: rules.proposed)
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
    /// the main actor: splitting a chapter and running the pipeline take milliseconds, and
    /// a library may have hundreds of chapters with audio.
    @concurrent
    private nonisolated static func changedSentences(
        of content: ChapterContent, bookID: String, from current: [ReplacementRule], to proposed: [ReplacementRule]
    ) async -> (current: [TTSSentence], proposed: [TTSSentence])? {
        let before = PreparedChapter.preparedSentences(
            of: content, pipeline: PreparedChapter.pipeline(rules: current, bookID: bookID))
        let after = PreparedChapter.preparedSentences(
            of: content, pipeline: PreparedChapter.pipeline(rules: proposed, bookID: bookID))
        return before == after ? nil : (before, after)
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
