import Foundation
import Listening
import Testing
import TTSPlanning
@testable import NovelHere

/// The Replacements page's lists (decision 121): the two sections, a change shown at once
/// and committed in order, a section's move naming only its own rules, and the facade's
/// list held while commits are under way.
@MainActor struct BookReplacementsTests {
    static let book = "book"

    static func rule(_ find: String, _ scope: ReplacementRule.Scope, isEnabled: Bool = true) -> ReplacementRule {
        ReplacementRule(pattern: find, replacement: "x", scope: scope, isEnabled: isEnabled, bookID: book)
    }

    /// Commits that wait to be let through, and what was committed.
    @MainActor final class Commits {
        private(set) var made: [RuleChange] = []
        /// The failure the next commits end with.
        var failure: String?
        /// Holds every commit until `release`.
        var holds = false
        private var held: [CheckedContinuation<Void, Never>] = []

        func commit(_ change: RuleChange) async -> String? {
            made.append(change)
            if holds { await withCheckedContinuation { held.append($0) } }
            return failure
        }

        /// Returns once `count` commits have started.
        func started(_ count: Int) async {
            while made.count < count { await Task.yield() }
        }

        /// Lets the oldest held commit through; those after it are still held.
        func releaseNext() {
            if !held.isEmpty { held.removeFirst().resume() }
        }

        func release() {
            holds = false
            let waiting = held
            held = []
            for continuation in waiting { continuation.resume() }
        }
    }

    let text1 = rule("一", .displayAndTTS)
    let text2 = rule("二", .displayAndTTS)
    let text3 = rule("三", .displayAndTTS)
    let said1 = rule("甲", .ttsOnly)
    let said2 = rule("乙", .ttsOnly)

    /// The book's rules as stored: the kinds interleaved, as they were added.
    var stored: [ReplacementRule] { [text1, said1, text2, said2, text3] }

    func model(_ commits: Commits) -> BookReplacements {
        let model = BookReplacements { await commits.commit($0) }
        model.received(stored, bookID: Self.book)
        return model
    }

    // MARK: - Sections

    @Test func eachSectionListsItsKindInOrder() {
        let model = model(Commits())
        #expect(model.isLoaded)
        #expect(model.text == [text1, text2, text3])
        #expect(model.pronunciation == [said1, said2])
        #expect(model.rules(.text) == model.text)
        #expect(model.rules(.pronunciation) == model.pronunciation)
    }

    @Test func rulesOfOtherBooksAndOfEveryBookAreLeftOut() {
        var other = Self.rule("他", .displayAndTTS)
        other.bookID = "other"
        var global = Self.rule("全", .ttsOnly)
        global.bookID = nil
        let model = BookReplacements { _ in nil }
        #expect(!model.isLoaded)
        model.received([other, text1, global, said1], bookID: Self.book)
        #expect(model.rules == [text1, said1])
    }

    // MARK: - Moves

    @Test func aMoveNamesOnlyItsSectionsRulesInTheirNewOrder() async {
        let commits = Commits()
        let model = model(commits)
        // The first text replacement dragged below the last.
        model.move(.text, from: [0], to: 3)
        #expect(model.text == [text2, text3, text1])
        #expect(model.pronunciation == [said1, said2])
        // The pronunciations stay at their places among all the rules.
        #expect(model.rules == [text2, said1, text3, said2, text1])
        await model.settled()
        #expect(commits.made == [.reorder([text2.id, text3.id, text1.id])])
    }

    @Test func aMoveOfPronunciationsLeavesTheTextReplacements() async {
        let commits = Commits()
        let model = model(commits)
        model.move(.pronunciation, from: [1], to: 0)
        #expect(model.rules == [text1, said2, text2, said1, text3])
        await model.settled()
        #expect(commits.made == [.reorder([said2.id, said1.id])])
    }

    @Test func aDragBackToItsPlaceIsNoChange() async {
        let commits = Commits()
        let model = model(commits)
        model.move(.text, from: [1], to: 1)
        model.move(.text, from: [1], to: 2)
        await model.settled()
        #expect(commits.made.isEmpty)
        #expect(model.rules == stored)
    }

    @Test func voiceOverMovesOnePlace() async {
        let commits = Commits()
        let model = model(commits)
        #expect(!model.canMove(text1, up: true))
        #expect(model.canMove(text1, up: false))
        #expect(!model.canMove(text3, up: false))
        model.move(text1, up: true)
        model.move(text1, up: false)
        #expect(model.text == [text2, text1, text3])
        model.move(text3, up: true)
        #expect(model.text == [text2, text3, text1])
        await model.settled()
        #expect(commits.made == [.reorder([text2.id, text1.id, text3.id]), .reorder([text2.id, text3.id, text1.id])])
    }

    /// The page's own arranging is the facade's (`RuleChange.reorder`).
    @Test func arrangingPermutesOnlyTheNamedRules() {
        let arranged = BookReplacements.arranged(stored, placing: [text3.id, UUID(), text1.id, text3.id])
        #expect(arranged == [text3, said1, text2, said2, text1])
        #expect(BookReplacements.arranged(stored, placing: []) == stored)
        #expect(BookReplacements.order(of: [text1, text2, text3], movingFrom: [2], to: 0) == [text3.id, text1.id, text2.id])
    }

    // MARK: - Saves, switches, removals

    @Test func aNewRuleGoesLastAndASavedOneKeepsItsPlace() async {
        let commits = Commits()
        let model = model(commits)
        let new = Self.rule("新", .displayAndTTS)
        #expect(await model.save(new))
        #expect(model.text == [text1, text2, text3, new])
        var changed = text2
        changed.replacement = "贰"
        #expect(await model.save(changed))
        #expect(model.text == [text1, changed, text3, new])
        #expect(commits.made == [.save(new), .save(changed)])
    }

    @Test func aRuleWhoseKindChangesMovesToTheOtherSection() async {
        let commits = Commits()
        let model = model(commits)
        var changed = text2
        changed.scope = .ttsOnly
        #expect(await model.save(changed))
        #expect(model.text == [text1, text3])
        // At its place among all the rules, as the stored list has it.
        #expect(model.pronunciation == [said1, changed, said2])
    }

    @Test func aSwitchIsOneSave() async {
        let commits = Commits()
        let model = model(commits)
        model.setEnabled(false, text1)
        #expect(model.text.first?.isEnabled == false)
        // Already so: nothing to save.
        model.setEnabled(true, said1)
        await model.settled()
        var off = text1
        off.isEnabled = false
        #expect(commits.made == [.save(off)])
    }

    @Test func aRemovedRuleGoesAtOnce() async {
        let commits = Commits()
        let model = model(commits)
        model.remove(said1)
        #expect(model.pronunciation == [said2])
        await model.settled()
        #expect(commits.made == [.remove(id: said1.id)])
    }

    // MARK: - The facade's list

    @Test func commitsAreMadeInTheOrderOfTheChanges() async {
        let commits = Commits()
        commits.holds = true
        let model = model(commits)
        model.remove(text1)
        model.setEnabled(false, said2)
        model.move(.text, from: [0], to: 2)
        await commits.started(1)
        // The second waits for the first.
        #expect(commits.made == [.remove(id: text1.id)])
        commits.release()
        await model.settled()
        var off = said2
        off.isEnabled = false
        #expect(commits.made == [.remove(id: text1.id), .save(off), .reorder([text3.id, text2.id])])
    }

    /// The sheet closes while the first of two changes is committed: the second, which the
    /// page showed as made, is made too, and the lists go once nothing more waits.
    @Test func aChangeStillWaitingIsMadeAfterTheSheetLetsTheListsGo() async {
        let commits = Commits()
        commits.holds = true
        var model: BookReplacements? = model(commits)
        weak let lists = model
        model?.setEnabled(false, text1)
        model?.setEnabled(false, said2)
        await commits.started(1)
        model = nil
        commits.release()
        // Bounded, so a change that is dropped fails the test and does not hang it.
        for _ in 0..<10_000 where commits.made.count < 2 { await Task.yield() }
        var off1 = text1
        off1.isEnabled = false
        var off2 = said2
        off2.isEnabled = false
        #expect(commits.made == [.save(off1), .save(off2)])
        for _ in 0..<10_000 where lists != nil { await Task.yield() }
        #expect(lists == nil)
    }

    @Test func aListFromBeforeAMoveDoesNotUndoIt() async {
        let commits = Commits()
        commits.holds = true
        let model = model(commits)
        model.move(.text, from: [0], to: 3)
        await commits.started(1)
        // The facade's list of an earlier change arrives while the move is committed.
        model.received(stored, bookID: Self.book)
        #expect(model.text == [text2, text3, text1])
        commits.release()
        await model.settled()
        #expect(model.text == [text2, text3, text1])
        // The list after the move is what shows from then on.
        model.received([text2, said1, text3, said2, text1], bookID: Self.book)
        #expect(model.rules == [text2, said1, text3, said2, text1])
    }

    @Test func aFailedCommitSaysWhyAndShowsTheStoredListAgain() async {
        let commits = Commits()
        commits.failure = "The book is no longer in the library."
        let model = model(commits)
        model.remove(text1)
        #expect(model.text == [text2, text3])
        await model.settled()
        #expect(model.failure == "The book is no longer in the library.")
        #expect(model.rules == stored)
    }

    @Test func aFailedSaveTellsTheEditor() async {
        let commits = Commits()
        commits.failure = "No"
        let model = model(commits)
        #expect(await model.save(Self.rule("新", .ttsOnly)) == false)
        #expect(model.rules == stored)
    }

    /// The stored list shows again only once nothing more is on its way.
    @Test func afterAFailureTheStoredListWaitsForTheCommitsBehindIt() async {
        let commits = Commits()
        commits.holds = true
        commits.failure = "No"
        let model = model(commits)
        model.remove(text1)
        model.remove(text2)
        await commits.started(1)
        commits.releaseNext()
        await commits.started(2)
        // The first has failed; the second is still on its way.
        #expect(model.failure == "No")
        #expect(model.text == [text3])
        commits.release()
        await model.settled()
        #expect(model.rules == stored)
    }
}
