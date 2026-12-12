import CoreModel
import Foundation
import ListeningContracts
import ListeningShared

// The chapters planning reads from `BookTextSource`, without planning being held by them.
//
// A chapter waits for its book's text replacements, which have no time limit (decision 121):
// a rule that backtracks without end never returns one. Planning is one pass at a time for
// every book (`runPass`), so a pass that awaited such a chapter would plan nothing for any
// other book either, the one being listened to included. A chapter is therefore read in a
// task of its own; a pass waits for it for `chapterReadGrace` and then goes on without it,
// and the read that ends later asks for a pass, which finds the chapter here.
extension SynthesisScheduler {
    typealias ChapterReadResult = Result<PreparedChapter, BookTextError>

    /// One chapter being read for planning.
    struct ChapterRead {
        let id: UInt64
        /// `textGeneration` when it started: a chapter read across a change is not kept.
        let generation: UInt64
        let task: Task<Void, Never>
        let grace: Task<Void, Never>
        /// The callers waiting, until the read ends or `chapterReadGrace` has passed.
        var waiters: [CheckedContinuation<ChapterReadResult?, Never>] = []
        /// `chapterReadGrace` has passed: nobody waits here any more.
        var isOverdue = false
    }

    /// The chapter, or why it cannot be read; nil while it is still being made (its book's
    /// replacements take long): the caller plans without it, and a pass follows when it is
    /// there. Never waits longer than `chapterReadGrace`.
    func chapterForPlanning(_ key: ChapterKey) async -> ChapterReadResult? {
        wantedChapters.insert(key)
        if let read = readChapters.removeValue(forKey: key) { return read }
        if chapterReads[key] == nil { startChapterRead(key) }
        guard let read = chapterReads[key], !read.isOverdue else { return nil }
        return await withCheckedContinuation { chapterReads[key]?.waiters.append($0) }
    }

    /// For tests: a shorter wait than `SchedulerTuning.chapterReadGrace`.
    func setChapterReadGrace(_ grace: Duration) {
        chapterReadGrace = grace
    }

    private func startChapterRead(_ key: ChapterKey) {
        lastChapterReadID &+= 1
        let id = lastChapterReadID
        let source = dependencies.bookText
        let patience = chapterReadGrace
        let task = Task {
            let result: ChapterReadResult
            do throws(BookTextError) {
                result = .success(try await source.chapter(bookID: key.bookID, index: key.chapterIndex))
            } catch {
                result = .failure(error)
            }
            await self.chapterRead(id, of: key, ended: result)
        }
        let grace = Task {
            do { try await Task.sleep(for: patience) } catch { return }
            self.chapterReadIsOverdue(id, of: key)
        }
        chapterReads[key] = ChapterRead(id: id, generation: textGeneration, task: task, grace: grace)
    }

    private func chapterRead(_ id: UInt64, of key: ChapterKey, ended result: ChapterReadResult) async {
        // Not one given up meanwhile (`dropUnwantedChapterReads`).
        guard let read = chapterReads[key], read.id == id else { return }
        chapterReads[key] = nil
        read.grace.cancel()
        guard read.isOverdue else {
            for waiter in read.waiters { waiter.resume(returning: result) }
            return
        }
        // The pass that asked went on without it: the chapter waits here for the next one,
        // unless the book's text changed since it was asked for.
        if read.generation == textGeneration { readChapters[key] = result }
        await runPass()
    }

    private func chapterReadIsOverdue(_ id: UInt64, of key: ChapterKey) {
        guard var read = chapterReads[key], read.id == id else { return }
        let waiters = read.waiters
        read.waiters = []
        read.isOverdue = true
        chapterReads[key] = read
        for waiter in waiters { waiter.resume(returning: nil) }
    }

    /// After a pass: a chapter still being read that the pass did not ask for is no longer
    /// planned (the book was closed, the download canceled or forgotten), so its read is
    /// canceled. That lets `BookTextSource` stop the matching for it (`BookTextError
    /// .replacementsUnfinished`): a rule that does not end would else keep its thread for a
    /// chapter nobody wants.
    func dropUnwantedChapterReads() {
        for (key, read) in chapterReads where read.isOverdue && !wantedChapters.contains(key) {
            read.task.cancel()
            read.grace.cancel()
            chapterReads[key] = nil
        }
        readChapters = readChapters.filter { wantedChapters.contains($0.key) }
        wantedChapters = []
    }
}
