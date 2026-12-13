import AudioStore
@testable import BookLibrary
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import Testing
import TTSPlanning
@testable import Listening
@testable import ListeningCoordinator
@testable import ListeningScheduler

/// Decision 121, through the facade: a "Read As" regex that does not end holds nothing but
/// the chapter it is applied to. Playback that asked for the chapter waits (or gives way to
/// a command), the editor's Save returns at once and reaches the library, and the price of
/// a change stops with the task that asked for it.
@MainActor @Suite(.serialized, .timeLimit(.minutes(2))) struct RunawayPronunciationTests {
    /// Passes `ReplacementRule.validate()` and does not end on a sentence of the test
    /// book's length (six times as long for every two characters more).
    static func runaway(bookID: String) -> ReplacementRule {
        ReplacementRule(pattern: "(.+)+x", replacement: "y", isRegex: true, bookID: bookID)
    }

    /// Playback asks for a chapter the rule holds. Switching the rule off is saved, reaches
    /// the library and returns promptly, and playback then opens the chapter under the new
    /// rules.
    @Test func switchingTheRuleOffReturnsAtOnceAndPlaybackGetsItsChapter() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        var slow = Self.runaway(bookID: book.id)
        try slow.validate()
        let fine = ReplacementRule(pattern: "故乡", replacement: "老家", bookID: book.id)
        try await rig.services.commitRuleChange(.save(fine))
        // Saving the rule itself prices nothing and waits for no chapter.
        try await rig.services.commitRuleChange(.save(slow))

        let opening = Task { try await rig.services.coordinator.open(bookID: book.id, at: .bookStart) }
        // Time for the expression to be deep in a sentence.
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.services.coordinator.snapshot.book?.bookID != book.id)
        // The reader's text needs no pronunciation: it is served meanwhile.
        _ = try await rig.services.library.shownChapter(bookID: book.id, index: 0)

        slow.isEnabled = false
        let clock = ContinuousClock()
        let saving = clock.now
        try await rig.services.commitRuleChange(.save(slow))
        #expect(clock.now - saving < .seconds(5))
        #expect(try await rig.database.replacementRules.all().first { $0.id == slow.id }?.isEnabled == false)
        try await opening.value
        #expect(clock.now - saving < .seconds(10))
        #expect(rig.services.coordinator.snapshot.book?.bookID == book.id)
        let chapter = try await rig.chapter(0, of: book.id)
        #expect(chapter.sentences.contains { $0.ttsText.contains("老家") })
        await rig.settle()
    }

    /// A command of the listener's does not wait with the chapter: the read gives way to
    /// it after its grace, as it does for a text rule, and the open ends as one a later command
    /// took the place of (`PlaybackError.gaveWay`): no failure to show.
    @Test func aCommandIsCarriedOutWhileTheChapterIsHeld() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        let slow = Self.runaway(bookID: book.id)
        try await rig.services.commitRuleChange(.save(slow))
        rig.services.coordinator.chapterReadGrace = .milliseconds(50)

        let opening = Task { () -> PlaybackError? in
            do throws(PlaybackError) {
                try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
                return nil
            } catch {
                return error
            }
        }
        try await Task.sleep(for: .milliseconds(200))
        let clock = ContinuousClock()
        let asked = clock.now
        await rig.services.coordinator.pause()
        #expect(clock.now - asked < .seconds(5))
        #expect(await opening.value == .gaveWay)

        // Removed: nothing is left running under it, and the book opens.
        try await rig.services.commitRuleChange(.remove(id: slow.id))
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        #expect(rig.services.coordinator.snapshot.book?.bookID == book.id)
        await rig.settle()
    }

    /// The price of a change applies the rules on both sides in full, without a time
    /// limit; the caller that no longer asks cancels, which stops the matching and throws.
    /// Nothing was saved.
    @Test func aPriceNobodyWaitsForStopsMatching() async throws {
        let (rig, book) = try await AudioInvalidationTests.rigWithStoredAudio()
        defer { rig.removeFiles() }
        let slow = Self.runaway(bookID: book.id)

        for discarding in [false, true] {
            let pricing = Task { () -> RuleChangeFailure? in
                do throws(RuleChangeFailure) {
                    if discarding {
                        try await rig.services.commitRuleChange(.save(slow), discardingInvalidatedAudio: true)
                    } else {
                        _ = try await rig.services.previewRuleChange(.save(slow))
                    }
                    return nil
                } catch {
                    return error
                }
            }
            try await Task.sleep(for: .milliseconds(200))
            let clock = ContinuousClock()
            let canceled = clock.now
            pricing.cancel()
            #expect(await pricing.value == .storage(.canceled))
            #expect(clock.now - canceled < .seconds(5))
            #expect(try await rig.database.replacementRules.all().isEmpty)
        }
    }

    /// The release review's finding, end to end, with one slot of each kind (a six-core
    /// iPhone had one for pronunciations): book A has a runaway "Read As" regex and a
    /// download in progress, whose chapter the scheduler asks for again in every pass, so
    /// it never loses its last request. Book B, with a harmless regex of its own, is
    /// opened for listening: its chapter is prepared at once, B opens, and nothing is said
    /// about a slow rule that B does not have. The download still waits for its chapter.
    @Test func aDownloadHeldByARunawayRuleDoesNotKeepAnotherBookFromPlaying() async throws {
        let rig = ServicesRig()
        rig.chapterSlots = (replacements: 1, preparations: 1)
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let held = try await rig.importBook()
        let played = try await rig.importBook(TestContent.book + "\n第七章\n尾声。")
        await rig.services.sceneBecameActive()
        await rig.settle()
        let library = rig.services.library
        let scheduler = rig.services.scheduler
        var slow = Self.runaway(bookID: held.id)
        try await rig.services.commitRuleChange(.save(slow))
        try await rig.services.commitRuleChange(
            .save(ReplacementRule(pattern: "故(乡)", replacement: "老$1", isRegex: true, bookID: played.id)))

        let download = try await rig.startDownload(held)
        await Self.waitUntil { library.preparationSlots.load.held == 1 }
        #expect(library.preparationSlots.load.held == 1)
        // Past the scheduler's grace, and asked for by pass after pass.
        try await Task.sleep(for: .milliseconds(1_200))
        for _ in 0..<5 { await scheduler.runPass() }
        #expect(await scheduler.chapterReads.keys.contains { $0.bookID == held.id })
        #expect(await !library.preparing.isEmpty)

        let clock = ContinuousClock()
        let asked = clock.now
        try await rig.services.coordinator.open(bookID: played.id, at: .bookStart)
        #expect(clock.now - asked < .seconds(5))
        #expect(rig.services.coordinator.snapshot.book?.bookID == played.id)
        #expect(rig.services.coordinator.snapshot.lastError == nil)
        print("decision 121: another book opened \(clock.now - asked) after asked, past a download held by a runaway pronunciation")
        // The download was not failed or stopped: its chapter is still asked for, and is
        // being prepared again.
        for _ in 0..<3 { await scheduler.runPass() }
        #expect(await scheduler.chapterReads.keys.contains { $0.bookID == held.id })
        #expect(try await rig.download(download)?.state == .active)
        await Self.waitUntil { library.preparationSlots.load.held == 1 }
        #expect(library.preparationSlots.load.held == 1)

        // The rule is put right: nothing is left matching.
        slow.isEnabled = false
        try await rig.services.commitRuleChange(.save(slow))
        await Self.waitUntil { library.preparationSlots.load == (0, 0) }
        #expect(library.preparationSlots.load == (0, 0))
        await rig.services.cancelDownload(download, keepingAudio: false)
        await rig.settle()
    }

    static func waitUntil(_ condition: () async -> Bool) async {
        for _ in 0..<2_500 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(4))
        }
    }
}
