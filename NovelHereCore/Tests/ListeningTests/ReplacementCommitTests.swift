import AudioStore
import BookLibrary
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import Testing
import TTSPlanning
@testable import Listening

/// Decision 121, the facade's side of Replacements: a commit tells the library, which says
/// what changed for whom; a book's rules are listed and arranged apart from the others; the
/// price of a change is taken from the stored text under each side's rules; and every
/// position the facade takes or hands out is a stored one, which no rule moves.
@MainActor @Suite(.serialized, .timeLimit(.minutes(2))) struct ReplacementCommitTests {
    typealias Collected = AudioInvalidationTests.Collected

    /// A launched rig with the test book and a second book that has 故乡 in it too.
    static func rigWithTwoBooks() async throws -> (rig: ServicesRig, book: BookRecord, other: BookRecord) {
        let rig = ServicesRig()
        try await rig.launch()
        let book = try await rig.importBook()
        let other = try await rig.importBook([TestContent.paragraphs[1], TestContent.paragraphs[2]].joined(separator: "\n"))
        return (rig, book, other)
    }

    // MARK: - What a commit announces

    @Test func aPerBookTextRuleSendsTextChangedForThatBookOnly() async throws {
        let (rig, book, other) = try await Self.rigWithTwoBooks()
        defer { rig.removeFiles() }
        let stored = try await rig.services.library.storedContent(bookID: book.id, index: 0)
        let otherBefore = try await rig.services.library.shownChapter(bookID: other.id, index: 0)
        #expect(stored.text.contains("故乡"))
        #expect(otherBefore.content.text.contains("故乡"))
        let changes = Collected(await rig.services.library.changes())

        let rule = ReplacementRule(pattern: "故乡", replacement: "老家", scope: .displayAndTTS, bookID: book.id)
        #expect(try await rig.services.commitRuleChange(.save(rule)) == .nothing)
        // Served before the commit returns.
        let shown = try await rig.services.library.shownChapter(bookID: book.id, index: 0)
        #expect(shown.content.text == stored.text.replacingOccurrences(of: "故乡", with: "老家"))
        #expect(!shown.offsets.isIdentity)
        #expect(try await rig.services.library.storedContent(bookID: book.id, index: 0) == stored)
        #expect(try await rig.services.library.shownChapter(bookID: other.id, index: 0) == otherBefore)
        // Once: the observation of the table brings the same rules and is not passed on.
        await rig.run(for: 0.5)
        #expect(changes.elements == [.textChanged(bookID: book.id)])

        // Switched off: the stored text is shown again.
        var off = rule
        off.isEnabled = false
        try await rig.services.commitRuleChange(.save(off))
        #expect(try await rig.services.library.shownChapter(bookID: book.id, index: 0) == ShownChapter(stored: stored))
        await rig.run(for: 0.5)
        #expect(changes.elements == [.textChanged(bookID: book.id), .textChanged(bookID: book.id)])
    }

    @Test func aPronunciationRuleSendsRulesChangedWithItsBook() async throws {
        let (rig, book, other) = try await Self.rigWithTwoBooks()
        defer { rig.removeFiles() }
        let before = try await rig.chapter(0, of: book.id)
        let index = try #require(before.sentences.firstIndex { $0.ttsText.contains("故乡") })
        let otherBefore = try await rig.chapter(0, of: other.id)
        let changes = Collected(await rig.services.library.changes())

        let rule = ReplacementRule(pattern: "故乡", replacement: "老家", scope: .ttsOnly, bookID: book.id)
        #expect(try await rig.services.commitRuleChange(.save(rule)) == .nothing)
        let after = try await rig.chapter(0, of: book.id)
        #expect(after.text == before.text)
        #expect(after.offsets.isIdentity)
        #expect(after.sentences.map(\.storedRange) == before.sentences.map(\.storedRange))
        #expect(after.sentences[index].ttsText.contains("老家"))
        #expect(try await rig.chapter(0, of: other.id).sentences == otherBefore.sentences)
        await rig.run(for: 0.5)
        #expect(changes.elements == [.rulesChanged(bookID: book.id)])

        // A change that changes nothing in effect (the rule switched off and saved again as
        // it is) is announced once, for the switch.
        var off = rule
        off.isEnabled = false
        try await rig.services.commitRuleChange(.save(off))
        try await rig.services.commitRuleChange(.save(off))
        await rig.run(for: 0.5)
        #expect(changes.elements == [.rulesChanged(bookID: book.id), .rulesChanged(bookID: book.id)])
    }

    // MARK: - A book's own rules

    /// The page's two sections each pass their own ids: the named rules change places among
    /// themselves, the rules for every book and the other book's stay between them, and the
    /// library shows the text under the new order.
    @Test func reorderWithinABookKeepsGlobalRulesInPlace() async throws {
        let (rig, book, other) = try await Self.rigWithTwoBooks()
        defer { rig.removeFiles() }
        let first = ReplacementRule(pattern: "故乡", replacement: "老家", scope: .displayAndTTS, bookID: book.id)
        let global = ReplacementRule(pattern: "我", replacement: "wǒ")
        let second = ReplacementRule(pattern: "老家", replacement: "家乡", scope: .displayAndTTS, bookID: book.id)
        let others = ReplacementRule(pattern: "故乡", replacement: "", scope: .displayAndTTS, bookID: other.id)
        let spoken = ReplacementRule(pattern: "严寒", replacement: "大冷", bookID: book.id)
        var own = rig.services.replacementRules(bookID: book.id).makeAsyncIterator()
        #expect(await own.next(isolation: #isolation) == [])
        for rule in [first, global, second, others, spoken] {
            try await rig.services.commitRuleChange(.save(rule))
        }
        var seen = await own.next(isolation: #isolation)
        while let list = seen, list.count < 3 { seen = await own.next(isolation: #isolation) }
        #expect(seen == [first, second, spoken])
        let stored = try await rig.services.library.storedContent(bookID: book.id, index: 0).text
        // 故乡 -> 老家 -> 家乡.
        #expect(try await rig.services.library.displayChapter(bookID: book.id, index: 0).text
            == stored.replacingOccurrences(of: "故乡", with: "家乡"))

        let changes = Collected(await rig.services.library.changes())
        try await rig.services.commitRuleChange(.reorder([second.id, UUID(), first.id]))
        #expect(try await rig.database.replacementRules.all() == [second, global, first, others, spoken])
        #expect(await own.next(isolation: #isolation) == [second, first, spoken])
        // 老家 -> 家乡 finds nothing yet; then 故乡 -> 老家.
        #expect(try await rig.services.library.displayChapter(bookID: book.id, index: 0).text
            == stored.replacingOccurrences(of: "故乡", with: "老家"))
        await rig.run(for: 0.5)
        #expect(changes.elements == [.textChanged(bookID: book.id)])

        // The book's pronunciation named first takes the first of the three places, ahead of
        // the pronunciation for every book: the text rules keep their order, so only what
        // is spoken is said to have changed.
        try await rig.services.commitRuleChange(.reorder([spoken.id, second.id, first.id]))
        #expect(try await rig.database.replacementRules.all() == [spoken, global, second, others, first])
        #expect(await own.next(isolation: #isolation) == [spoken, second, first])
        #expect(try await rig.services.library.displayChapter(bookID: book.id, index: 0).text
            == stored.replacingOccurrences(of: "故乡", with: "老家"))
        await rig.run(for: 0.5)
        #expect(changes.elements == [.textChanged(bookID: book.id), .rulesChanged(bookID: book.id)])
    }

    /// What the facade's own copy of the list becomes is what the table holds
    /// (`RuleChange.applied` mirrors `ReplacementRuleRepository`), for every kind of change.
    @Test func theAppliedListIsTheStoredList() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        var rules = ["甲", "乙", "丙", "丁", "戊"].enumerated().map { index, pattern in
            ReplacementRule(pattern: pattern, replacement: "x", bookID: index.isMultiple(of: 2) ? book.id : nil)
        }
        var expected: [ReplacementRule] = []
        var changed = rules[1]
        changed.replacement = "y"
        let changes: [RuleChange] = rules.map { .save($0) } + [
            .reorder([rules[4].id, rules[0].id]), .save(changed), .reorder([rules[3].id, rules[3].id, UUID(), rules[2].id]),
            .remove(id: rules[4].id), .reorder([rules[4].id, rules[1].id, rules[0].id]), .reorder([]), .remove(id: UUID()),
        ]
        rules[1] = changed
        for change in changes {
            expected = change.applied(to: expected)
            try await rig.services.commitRuleChange(change)
            #expect(try await rig.database.replacementRules.all() == expected)
        }
        #expect(expected.map(\.pattern) == ["乙", "丁", "丙", "甲"])
    }

    // MARK: - Positions are stored positions

    /// The reader hands in and gets back offsets into the stored text: a text rule that
    /// shortens the chapter in front of the place moves nothing, and a place past the end of
    /// the shown text is a place still.
    @Test func readingPositionRoundTripsThroughATextRule() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        let stored = try await rig.services.library.storedContent(bookID: book.id, index: 2)
        let length = (stored.text as NSString).length
        let place = TextPosition(chapterIndex: 2, utf16Offset: length - 3)
        await rig.services.saveReadingPosition(place, bookID: book.id)
        #expect(try await rig.services.readingPosition(bookID: book.id) == place)

        // Every sentence end and the character before it go: the shown text is shorter.
        let rule = ReplacementRule(pattern: ".。", replacement: "", isRegex: true, scope: .displayAndTTS, bookID: book.id)
        try await rig.services.commitRuleChange(.save(rule))
        let shown = try await rig.services.library.shownChapter(bookID: book.id, index: 2)
        #expect(shown.offsets.shownLength < length - 3)
        #expect(shown.offsets.storedLength == length)
        #expect(try await rig.services.readingPosition(bookID: book.id) == place)
        #expect(try await rig.services.savedPositions(bookID: book.id).reading?.position == place)

        // Saved under the rule: as handed in, with the stored text's hash.
        let later = TextPosition(chapterIndex: 2, utf16Offset: length - 1)
        await rig.services.saveReadingPosition(later, bookID: book.id)
        #expect(try await rig.services.readingPosition(bookID: book.id) == later)
        let row = try #require(try await rig.database.positions.position(bookID: book.id, kind: .reading))
        #expect(row.position == later)
        #expect(row.chapterTextHash == (try rig.database.books.chapter(bookID: book.id, index: 2))?.textHash)
        var positions = rig.services.positions().makeAsyncIterator()
        #expect(await positions.next(isolation: #isolation)?[book.id]?.reading?.position == later)

        try await rig.services.commitRuleChange(.remove(id: rule.id))
        #expect(try await rig.services.readingPosition(bookID: book.id) == later)
    }

    /// A bookmark is made and listed at its stored place, within the chapter's stored
    /// length, and a change of the rules neither moves it nor makes a second one of it.
    @Test func bookmarksAreStoredPlacesThatNoRuleMoves() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        let length = try #require(try rig.database.books.chapter(bookID: book.id, index: 1)?.utf16Length)
        let rule = ReplacementRule(pattern: ".。", replacement: "", isRegex: true, scope: .displayAndTTS, bookID: book.id)
        try await rig.services.commitRuleChange(.save(rule))
        let shown = try await rig.services.library.shownChapter(bookID: book.id, index: 1)
        #expect(shown.offsets.shownLength < length - 2)

        var lists = rig.services.bookmarks(bookID: book.id).makeAsyncIterator()
        #expect(await lists.next(isolation: #isolation) == [])
        // Past the shown text's end, inside the stored text: kept where it is.
        let place = TextPosition(chapterIndex: 1, utf16Offset: length - 2)
        let bookmark = try await rig.services.addBookmark(at: place, bookID: book.id)
        #expect(bookmark.position == place)
        #expect(await lists.next(isolation: #isolation) == [bookmark])
        // Past the stored text's end: its end.
        let end = try await rig.services.addBookmark(
            at: TextPosition(chapterIndex: 1, utf16Offset: length + 40), bookID: book.id)
        #expect(end.position == TextPosition(chapterIndex: 1, utf16Offset: length))
        #expect(await lists.next(isolation: #isolation) == [bookmark, end])

        try await rig.services.commitRuleChange(.remove(id: rule.id))
        #expect(try await rig.services.addBookmark(at: place, bookID: book.id) == bookmark)
        #expect(try await rig.database.bookmarks.bookmarks(bookID: book.id) == [bookmark, end])
    }

    // MARK: - The price of a change

    /// With a text rule in effect, the side of the price that stands for "now" is what the
    /// library serves now: the stored chapter under the rules, not the shown chapter under
    /// them once more.
    @Test func thePriceIsTakenFromTheStoredTextUnderEachSidesRules() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        // Applied twice it would give other text again.
        let doubled = ReplacementRule(pattern: "故乡", replacement: "故乡故乡", scope: .displayAndTTS, bookID: book.id)
        try await rig.services.commitRuleChange(.save(doubled))
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 30)
        await rig.services.coordinator.pause()
        await rig.settle()
        let rows = try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }
        #expect(!rows.isEmpty)

        let spoken = ReplacementRule(pattern: "故乡", replacement: "老家")
        func expected(_ rules: [ReplacementRule]) async throws -> StoredAudioAmount {
            var total = StoredAudioAmount.nothing
            for chapter in try await rig.services.audioStore.chaptersWithAudio() {
                let current = try await rig.chapter(chapter.chapterIndex, of: chapter.bookID).sentences
                let stored = try await rig.services.library.storedContent(
                    bookID: chapter.bookID, index: chapter.chapterIndex)
                let proposed = PreparedChapter.preparedSentences(ofStored: stored, rules: rules, bookID: chapter.bookID)
                total.add(try await rig.services.audioStore.invalidationPreview(
                    bookID: chapter.bookID, chapterIndex: chapter.chapterIndex, current: current, proposed: proposed))
            }
            return total
        }
        let preview = try await rig.services.previewRuleChange(.save(spoken))
        #expect(preview.seconds > 0)
        #expect(preview == (try await expected([doubled, spoken])))
        // A rule that matches nothing of the shown text costs nothing (the text rule is not
        // counted as a change on either side).
        #expect(try await rig.services.previewRuleChange(.save(ReplacementRule(pattern: "没有的字", replacement: "x"))) == .nothing)
        #expect(try await rig.services.previewRuleChange(.reorder([doubled.id])) == .nothing)

        // Taking the text rule away is priced the same way, and discarding removes that.
        let removal = try await rig.services.previewRuleChange(.remove(id: doubled.id))
        #expect(removal.seconds > 0)
        #expect(removal == (try await expected([])))
        #expect(try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }.map(\.id) == rows.map(\.id))
        let removed = try await rig.services.commitRuleChange(.remove(id: doubled.id), discardingInvalidatedAudio: true)
        #expect(removed == removal)
        let left = Set(try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }.map(\.id))
        #expect(left == Set(rows.map(\.id)).subtracting(removal.pieceIDs))
        #expect(try rig.storeProblems() == [])
    }

    /// A rule the pipeline would ignore is refused before anything is read or priced.
    @Test func aPreviewRefusesAnInvalidRule() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        await #expect(throws: RuleChangeFailure.invalidRule(.emptyPattern)) {
            try await rig.services.previewRuleChange(.save(ReplacementRule(pattern: "", replacement: "x")))
        }
        await #expect(throws: RuleChangeFailure.invalidRule(.invalidRegex)) {
            try await rig.services.previewRuleChange(
                .save(ReplacementRule(pattern: "(", replacement: "", isRegex: true, scope: .displayAndTTS)))
        }
        // An empty replacement is a deletion, not a mistake.
        let deletion = ReplacementRule(pattern: "故乡", replacement: "", scope: .displayAndTTS)
        #expect(try await rig.services.previewRuleChange(.save(deletion)) == .nothing)
        #expect(try await rig.services.previewRuleChange(.reorder([UUID()])) == .nothing)
    }

    // MARK: - The editor

    /// The editor's count is taken in the text the rule would see: under the book's text
    /// rules that come before it.
    @Test func matchesAreCountedInTheTextTheRuleSees() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        let stored = try await rig.services.library.storedContent(bookID: book.id, index: 0).text
        let count = stored.components(separatedBy: "故乡").count - 1
        #expect(count > 0)
        let unsaved = ReplacementRule(pattern: "故乡", replacement: "老家", scope: .displayAndTTS, bookID: book.id)
        #expect(await rig.services.matchCount(of: unsaved, bookID: book.id, chapterIndex: 0) == count)

        try await rig.services.commitRuleChange(.save(unsaved))
        // The saved rule sees the text before itself; a new one sees the text after it.
        #expect(await rig.services.matchCount(of: unsaved, bookID: book.id, chapterIndex: 0) == count)
        let next = ReplacementRule(pattern: "老家", replacement: "家", scope: .displayAndTTS, bookID: book.id)
        #expect(await rig.services.matchCount(of: next, bookID: book.id, chapterIndex: 0) == count)
        let gone = ReplacementRule(pattern: "故乡", replacement: "gùxiāng", bookID: book.id)
        #expect(await rig.services.matchCount(of: gone, bookID: book.id, chapterIndex: 0) == 0)
        let regex = ReplacementRule(pattern: "老.", replacement: "", isRegex: true, scope: .displayAndTTS, bookID: book.id)
        #expect(await rig.services.matchCount(of: regex, bookID: book.id, chapterIndex: 0) ?? 0 >= count)
        let broken = ReplacementRule(pattern: "(", replacement: "", isRegex: true, scope: .displayAndTTS, bookID: book.id)
        #expect(await rig.services.matchCount(of: broken, bookID: book.id, chapterIndex: 0) == 0)
        // No rule of the book has been left out as too slow.
        #expect(await rig.services.stalledRules(bookID: book.id) == [])
    }
}
