import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import Synchronization
import Testing
import TTSPlanning
@testable import Listening
@testable import ListeningScheduler

/// PLAN 6.2: a piece becomes invalid when the TTS text of its sentences changes (a rule
/// edit) or the voice changes; before such a change takes effect HereBook shows how much
/// stored audio it invalidates and offers to keep the old audio.
@MainActor @Suite(.serialized, .timeLimit(.minutes(2))) struct AudioInvalidationTests {
    static let rule = ReplacementRule(pattern: "故乡", replacement: "老家")

    /// A rig with stored cloud audio of the first chapters of a book.
    static func rigWithStoredAudio() async throws -> (ServicesRig, BookRecord) {
        let rig = ServicesRig()
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 30)
        await rig.services.coordinator.pause()
        await rig.settle()
        return (rig, book)
    }

    /// What the store says the rule would invalidate, chapter by chapter, summed: the
    /// figure the preview must give.
    static func storeInvalidation(of rules: [ReplacementRule], in rig: ServicesRig) async throws -> StoredAudioAmount {
        var total = StoredAudioAmount.nothing
        for chapter in try await rig.services.audioStore.chaptersWithAudio() {
            let current = try await rig.chapter(chapter.chapterIndex, of: chapter.bookID).sentences
            let content = try await rig.services.library.displayChapter(bookID: chapter.bookID, index: chapter.chapterIndex)
            let proposed = PreparedChapter.preparedSentences(
                of: content, pipeline: PreparedChapter.pipeline(rules: rules, bookID: chapter.bookID))
            total.add(try await rig.services.audioStore.invalidationPreview(
                bookID: chapter.bookID, chapterIndex: chapter.chapterIndex, current: current, proposed: proposed))
        }
        return total
    }

    /// The preview prices the change and changes nothing; the commit (keeping the old
    /// audio) saves it and has the library speak the new text before it returns, telling
    /// it once; every piece stays, and undoing the change makes the old audio serve again.
    @Test func aRuleChangeIsPricedFirstAndKeepsTheOldAudio() async throws {
        let (rig, book) = try await Self.rigWithStoredAudio()
        defer { rig.removeFiles() }
        let other = try await rig.importBook(TestContent.paragraphs[3])
        let rows = try rig.pieceRows(bookID: book.id).map(\.id)
        #expect(!rows.isEmpty)

        let preview = try await rig.services.previewRuleChange(.save(Self.rule))
        #expect(preview.seconds > 0)
        #expect(preview == (try await Self.storeInvalidation(of: [Self.rule], in: rig)))
        // A rule that matches nothing stored, and one for a book without audio, cost nothing.
        #expect(try await rig.services.previewRuleChange(.save(ReplacementRule(pattern: "没有的字", replacement: "x"))) == .nothing)
        var forOther = Self.rule
        forOther.bookID = other.id
        #expect(try await rig.services.previewRuleChange(.save(forOther)) == .nothing)
        #expect(try await rig.database.replacementRules.all().isEmpty)

        let coverage = try await Self.coveredSentences(of: book.id, in: rig)
        let changes = Collected(await rig.services.library.changes())
        #expect(try await rig.services.commitRuleChange(.save(Self.rule)) == preview)
        #expect(try await rig.database.replacementRules.all() == [Self.rule])
        let changed = try await rig.chapter(0, of: book.id)
        #expect(changed.sentences.contains { $0.ttsText.contains("老家") })
        await rig.settle()
        #expect(changes.elements == [.rulesChanged(bookID: nil)])
        #expect(try rig.pieceRows(bookID: book.id).map(\.id) == rows)
        #expect(try await Self.coveredSentences(of: book.id, in: rig) != coverage)

        // Undone: nothing stored is invalidated by that, and the old audio serves again.
        #expect(try await rig.services.commitRuleChange(.remove(id: Self.rule.id)) == .nothing)
        #expect(try await Self.coveredSentences(of: book.id, in: rig) == coverage)
    }

    /// The commit tells the library itself, not through the observation of the table
    /// (stopped here): the next chapter read after it returns has the new text.
    @Test func aRuleCommitReachesTheLibraryBeforeItReturns() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        let before = try await rig.chapter(0, of: book.id)
        let index = try #require(before.sentences.firstIndex { $0.ttsText.contains("故乡") })
        for observer in rig.services.observers { observer.cancel() }
        try await rig.services.commitRuleChange(.save(Self.rule))
        #expect(try await rig.chapter(0, of: book.id).sentences[index].ttsText.contains("老家"))
    }

    /// Discarding removes, rows and files, exactly the pieces the preview named.
    @Test func aRuleChangeThatDiscardsRemovesWhatThePreviewNamed() async throws {
        let (rig, book) = try await Self.rigWithStoredAudio()
        defer { rig.removeFiles() }
        // Every sentence's TTS text changes: no piece serves anything afterward.
        let everything = ReplacementRule(pattern: ".+", replacement: "嗯", isRegex: true)
        let preview = try await rig.services.previewRuleChange(.save(everything))
        let complete = try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }
        #expect(!complete.isEmpty)
        #expect(Set(preview.pieceIDs) == Set(complete.map(\.id)))
        #expect(preview.byteCount == complete.reduce(0) { $0 + Int64($1.byteCount) })

        let removed = try await rig.services.commitRuleChange(.save(everything), discardingInvalidatedAudio: true)
        #expect(removed == preview)
        #expect(try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }.isEmpty)
        #expect(rig.audioFiles().complete.isEmpty)
        #expect(try rig.storeProblems() == [])
    }

    /// A rule the pipeline would ignore is refused, and nothing is saved.
    @Test func anInvalidRuleIsRefused() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        await #expect(throws: RuleChangeFailure.invalidRule(.emptyPattern)) {
            try await rig.services.commitRuleChange(.save(ReplacementRule(pattern: "", replacement: "x")))
        }
        await #expect(throws: RuleChangeFailure.invalidRule(.invalidRegex)) {
            try await rig.services.commitRuleChange(.save(ReplacementRule(pattern: "(", replacement: "x", isRegex: true)))
        }
        #expect(try await rig.database.replacementRules.all().isEmpty)
    }

    /// Re-importing the config with another voice: the preview gives the old voice's stored
    /// audio, unless another config has that voice; keeping it leaves every piece, and
    /// discarding removes them.
    @Test func aVoiceChangeIsPricedFirstAndKeepsOrDiscardsTheOldAudio() async throws {
        let (rig, book) = try await Self.rigWithStoredAudio()
        defer { rig.removeFiles() }
        let original = try String(contentsOf: TestContent.configFile, encoding: .utf8)
        let otherVoice = try rig.services.previewConfigImport(
            json: Data(original.replacingOccurrences(of: "zh-CN-XiaoxiaoNeural", with: "zh-CN-YunxiNeural").utf8))
        let rows = try rig.pieceRows(bookID: book.id)
        let voice = try #require(rows.first?.fingerprint)
        let stored = try await rig.services.audioStore.audio(of: voice)
        #expect(stored.seconds > 0)
        #expect(try await rig.services.previewConfigImportAudio(otherVoice) == stored)

        // Another config with the voice keeps its audio in use.
        let sameVoice = try rig.services.previewConfigImport(
            json: Data(original.replacingOccurrences(of: TestContent.configID, with: "same-voice").utf8))
        try await rig.services.commitConfigImport(sameVoice)
        #expect(try await rig.services.previewConfigImportAudio(otherVoice) == .nothing)
        try await rig.services.removeConfig(id: "same-voice")

        try await rig.services.commitConfigImport(otherVoice)
        #expect(try rig.pieceRows(bookID: book.id).map(\.id) == rows.map(\.id))
        // Back to the old voice: its audio is in use again, nothing to price.
        let back = try rig.services.previewConfigImport(json: Data(original.utf8))
        #expect(try await rig.services.previewConfigImportAudio(back) == .nothing)
        try await rig.services.commitConfigImport(back)

        try await rig.services.commitConfigImport(otherVoice, discardingUnusedAudio: true)
        #expect(try rig.pieceRows(bookID: book.id).isEmpty)
        #expect(rig.audioFiles().complete.isEmpty)
        #expect(await rig.services.scheduler.roster.usable.first?.azure.voice == "zh-CN-YunxiNeural")
    }

    /// The sentences of the book's chapters with stored audio that the audio serves now.
    static func coveredSentences(of bookID: String, in rig: ServicesRig) async throws -> [Int: [Int]] {
        let voice = try #require(try rig.pieceRows(bookID: bookID).first?.fingerprint)
        var covered: [Int: [Int]] = [:]
        for chapter in try await rig.services.audioStore.chaptersWithAudio(bookID: bookID) {
            let sentences = try await rig.chapter(chapter.chapterIndex, of: bookID).sentences
            let map = try #require(try await rig.services.audioStore.storedAudio(
                bookID: bookID, chapterIndex: chapter.chapterIndex, fingerprints: [voice], sentences: sentences
            )[voice]?.coverage)
            covered[chapter.chapterIndex] = sentences.indices.filter { map.isCovered($0) }
        }
        return covered
    }

    /// Everything a stream yields, as it comes.
    final class Collected<Element: Sendable>: Sendable {
        private let seen = Mutex<[Element]>([])
        var elements: [Element] { seen.withLock { $0 } }

        init(_ stream: AsyncStream<Element>) {
            Task {
                for await element in stream { self.append(element) }
            }
        }

        private func append(_ element: Element) {
            seen.withLock { $0.append(element) }
        }
    }
}
