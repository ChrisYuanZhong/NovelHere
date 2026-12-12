import BookLibrary
import Foundation
import Listening
import ListeningShared
import Observation
import SwiftUI
import TTSPlanning

/// One book's replacements as its Replacements page lists them (decision 121): the text
/// replacements and the pronunciations, each in the order they are applied, and which of
/// them the library has left out as too slow. Owned by the contents sheet, so the lists stay
/// while another segment shows.
///
/// Every change (a save, a removal, a switch, a move) shows in the lists at once and is one
/// commit (`NovelHereServices.commitRuleChange`, keeping the stored audio), made in the order
/// the changes were made. The library then serves the book's text under the new rules and
/// the reader under the sheet lays out again by itself; nothing here tells it to.
///
/// The facade's list arrives a moment after each commit. While commits are under way it is
/// only kept, so a move is never shown undone by the list from before it; once none is, the
/// newest list is what shows. A commit that fails says why (`failure`) and the stored list
/// shows again.
@Observable
final class BookReplacements {
    /// Makes one change; the failure's wording, nil when it was made.
    typealias Commit = @MainActor (RuleChange) async -> String?

    /// The book's rules of both kinds in the order they are applied, as the page shows them:
    /// the stored list with the changes under way made.
    private(set) var rules: [ReplacementRule] = []
    /// The text replacements, in order.
    var text: [ReplacementRule] { Self.split(rules).text }
    /// The pronunciations, in order.
    var pronunciation: [ReplacementRule] { Self.split(rules).pronunciation }
    /// The first list has arrived.
    private(set) var isLoaded = false
    /// The rules the library left out of this book because they took too long
    /// (`NovelHereServices.stalledRules`).
    private(set) var stalled: Set<UUID> = []
    /// The last change that failed, worded for an alert.
    var failure: String?

    @ObservationIgnored private var commit: Commit?
    /// The book's rules as the facade listed them last.
    @ObservationIgnored private var stored: [ReplacementRule] = []
    /// Commits asked for and not finished.
    @ObservationIgnored private var pending = 0
    /// A commit failed since the stored list last showed.
    @ObservationIgnored private var showsStoredNext = false
    /// The last commit asked for: the next one waits for it.
    @ObservationIgnored private var last: Task<Bool, Never>?

    /// - Parameter commit: how a change is made; nil until `follow` gives the facade's.
    init(commit: Commit? = nil) {
        self.commit = commit
    }

    // MARK: - Following the facade

    /// Lists the book's rules, now and after every change, until the task is canceled.
    func follow(bookID: String, services: NovelHereServices) async {
        if commit == nil {
            commit = { change in
                do throws(RuleChangeFailure) {
                    try await services.commitRuleChange(change)
                    return nil
                } catch {
                    return error.message
                }
            }
        }
        for await rules in services.replacementRules(bookID: bookID) {
            received(rules, bookID: bookID)
        }
    }

    /// Keeps `stalled` as the library has it, until the task is canceled. The library has no
    /// stream of it: it sends `.textChanged` for the book when it leaves a rule out, and when
    /// the book's text rules change, which lets every rule in again.
    func followStalls(bookID: String, services: NovelHereServices) async {
        // Taken before the first read, so no change falls between the two.
        let changes = await services.library.changes()
        stalled = await services.stalledRules(bookID: bookID)
        for await change in changes {
            guard case .textChanged(let changed) = change, changed == nil || changed == bookID else { continue }
            stalled = await services.stalledRules(bookID: bookID)
        }
    }

    /// The facade's list of the book's rules.
    func received(_ rules: [ReplacementRule], bookID: String) {
        stored = rules.filter { $0.bookID == bookID }
        isLoaded = true
        if pending == 0 { showStored() }
    }

    private func showStored() {
        showsStoredNext = false
        rules = stored
    }

    /// A book's rules by kind, each kind in the order given.
    static func split(_ rules: [ReplacementRule]) -> (text: [ReplacementRule], pronunciation: [ReplacementRule]) {
        (rules.filter { $0.scope == .displayAndTTS }, rules.filter { $0.scope == .ttsOnly })
    }

    func rules(_ kind: ReplacementDraft.Kind) -> [ReplacementRule] {
        switch kind {
        case .text: text
        case .pronunciation: pronunciation
        }
    }

    // MARK: - Changes

    /// Saves a new rule (it goes last) or a changed one (it keeps its place among the book's
    /// rules, also when its kind changed). False when the save failed.
    func save(_ rule: ReplacementRule) async -> Bool {
        rules = Self.saving(rule, in: rules)
        return await enqueue(.save(rule)).value
    }

    func remove(_ rule: ReplacementRule) {
        rules.removeAll { $0.id == rule.id }
        enqueue(.remove(id: rule.id))
    }

    func setEnabled(_ isEnabled: Bool, _ rule: ReplacementRule) {
        guard rule.isEnabled != isEnabled else { return }
        var changed = rule
        changed.isEnabled = isEnabled
        rules = Self.saving(changed, in: rules)
        enqueue(.save(changed))
    }

    /// A drag within one section: its rules take, in their new order, the places they hold
    /// among all the rules (`RuleChange.reorder` with the section's ids), so neither section
    /// moves past the other's rules.
    func move(_ kind: ReplacementDraft.Kind, from source: IndexSet, to destination: Int) {
        let ids = Self.order(of: rules(kind), movingFrom: source, to: destination)
        guard ids != rules(kind).map(\.id) else { return }
        rules = Self.arranged(rules, placing: ids)
        enqueue(.reorder(ids))
    }

    /// One place up or down in its section (VoiceOver's actions).
    func move(_ rule: ReplacementRule, up: Bool) {
        let kind = ReplacementDraft.Kind(rule.scope)
        guard let index = rules(kind).firstIndex(where: { $0.id == rule.id }), canMove(rule, up: up) else { return }
        move(kind, from: [index], to: up ? index - 1 : index + 2)
    }

    func canMove(_ rule: ReplacementRule, up: Bool) -> Bool {
        let rules = rules(ReplacementDraft.Kind(rule.scope))
        guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return false }
        return up ? index > 0 : index < rules.count - 1
    }

    /// `rules` with `rule` saved, as `RuleChange.save` saves it: in place of the rule with
    /// its id, else last.
    static func saving(_ rule: ReplacementRule, in rules: [ReplacementRule]) -> [ReplacementRule] {
        guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return rules + [rule] }
        var rules = rules
        rules[index] = rule
        return rules
    }

    /// The ids of one section's rules after a drag, in their new order: what
    /// `RuleChange.reorder` is given.
    static func order(of section: [ReplacementRule], movingFrom source: IndexSet, to destination: Int) -> [UUID] {
        var section = section
        section.move(fromOffsets: source, toOffset: destination)
        return section.map(\.id)
    }

    /// `rules` with the rules named in `ids` arranged among themselves, as
    /// `RuleChange.reorder` arranges them: they take, in the order of `ids`, the places those
    /// same rules hold; every other rule stays where it is.
    static func arranged(_ rules: [ReplacementRule], placing ids: [UUID]) -> [ReplacementRule] {
        let byID = Dictionary(rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<UUID>()
        var named = ids.filter { byID[$0] != nil && seen.insert($0).inserted }.compactMap { byID[$0] }.makeIterator()
        return rules.map { seen.contains($0.id) ? named.next() ?? $0 : $0 }
    }

    // MARK: - Commits

    /// Asks for one commit after those asked for before it; its task's value is whether it
    /// was made.
    ///
    /// The task holds the lists until its commit is made (decision 121): a change the page
    /// showed as made is made also when the sheet closes while the commits before it are
    /// still under way. Nothing holds the task once it ends, so the lists go with the last
    /// of them.
    @discardableResult
    private func enqueue(_ change: RuleChange) -> Task<Bool, Never> {
        pending += 1
        let previous = last
        let task = Task {
            _ = await previous?.value
            let failure = await commit?(change)
            finished(failure)
            return failure == nil
        }
        last = task
        return task
    }

    /// Returns once every commit asked for so far has finished (tests).
    func settled() async {
        _ = await last?.value
    }

    private func finished(_ failure: String?) {
        pending -= 1
        if let failure {
            self.failure = failure
            showsStoredNext = true
        }
        // After a failure the lists show changes that were not made: the stored list again,
        // once nothing more is on its way. After a success they already show what is stored.
        if pending == 0, showsStoredNext { showStored() }
    }
}
