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
//
// Each read says who waits for it (`ChapterUrgency`): the book being listened to is read
// ahead of what a download reads, so a download's chapter that a rule holds for good, and
// that every pass asks for again, gives its place among the chapters being made to the one
// listening needs.
//
// The read itself always asks as a download does, and what is more urgent about it is a
// second request beside it (`ChapterRead.boost`), for as long as that holds. The source
// counts a chapter as its most urgent request, and gives up the making of one whose last
// request left: so a chapter listening no longer needs but a download still does becomes
// the download's by the second request ending, and what was made of it so far is kept. (A
// read that asked as listening could only be made less urgent by ending it and asking
// again, and the source, left without a request in between, started the chapter over:
// with a rule that takes a minute, at every such change.)
extension SynthesisScheduler {
    typealias ChapterReadResult = Result<PreparedChapter, BookTextError>

    /// One chapter being read for planning.
    struct ChapterRead {
        let id: UInt64
        /// `textGeneration` when it started: a chapter read across a change is not kept.
        let generation: UInt64
        /// Reads the chapter, asking as `.background`.
        let task: Task<Void, Never>
        let grace: Task<Void, Never>
        /// The most urgent it is asked for, which the source was told.
        var urgency: ChapterUrgency
        /// A second request for the same chapter while it is asked for more urgently than
        /// `.background`: the source counts the chapter as that urgent while this one
        /// waits. What it reads is left to `task`.
        var boost: Task<Void, Never>?
        /// The callers waiting, until the read ends or `chapterReadGrace` has passed.
        var waiters: [CheckedContinuation<ChapterReadResult?, Never>] = []
        /// `chapterReadGrace` has passed: nobody waits here any more.
        var isOverdue = false
    }

    /// The chapter, or why it cannot be read; nil while it is still being made (its book's
    /// replacements take long): the caller plans without it, and a pass follows when it is
    /// there. Never waits longer than `chapterReadGrace`.
    ///
    /// `urgency`: `.readAhead` for the book being listened to, `.background` for a download.
    func chapterForPlanning(_ key: ChapterKey, urgency: ChapterUrgency) async -> ChapterReadResult? {
        wantedChapters[key] = max(urgency, wantedChapters[key] ?? urgency)
        if let read = readChapters.removeValue(forKey: key) { return read }
        if chapterReads[key] == nil { startChapterRead(key) }
        raiseChapterRead(key, to: urgency)
        guard let read = chapterReads[key], !read.isOverdue else { return nil }
        return await withCheckedContinuation { chapterReads[key]?.waiters.append($0) }
    }

    /// For tests: a shorter wait than `SchedulerTuning.chapterReadGrace`.
    func setChapterReadGrace(_ grace: Duration) {
        chapterReadGrace = grace
    }

    /// The chapter being read is asked for more urgently than the source was told: by
    /// listening, when a download was reading it or when its read has just started.
    private func raiseChapterRead(_ key: ChapterKey, to urgency: ChapterUrgency) {
        guard let read = chapterReads[key], read.urgency < urgency else { return }
        read.boost?.cancel()
        let source = dependencies.bookText
        chapterReads[key]?.urgency = urgency
        chapterReads[key]?.boost = Task {
            _ = try? await source.chapter(bookID: key.bookID, index: key.chapterIndex, urgency: urgency)
        }
    }

    private func startChapterRead(_ key: ChapterKey) {
        lastChapterReadID &+= 1
        let id = lastChapterReadID
        let source = dependencies.bookText
        let patience = chapterReadGrace
        let task = Task {
            let result: ChapterReadResult
            do throws(BookTextError) {
                result = .success(
                    try await source.chapter(bookID: key.bookID, index: key.chapterIndex, urgency: .background))
            } catch {
                result = .failure(error)
            }
            await self.chapterRead(id, of: key, ended: result)
        }
        let grace = Task {
            do { try await Task.sleep(for: patience) } catch { return }
            self.chapterReadIsOverdue(id, of: key)
        }
        chapterReads[key] = ChapterRead(
            id: id, generation: textGeneration, task: task, grace: grace, urgency: .background)
    }

    private func chapterRead(_ id: UInt64, of key: ChapterKey, ended result: ChapterReadResult) async {
        // Not one given up meanwhile (`dropUnwantedChapterReads`).
        guard let read = chapterReads[key], read.id == id else { return }
        chapterReads[key] = nil
        read.grace.cancel()
        read.boost?.cancel()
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
    ///
    /// A chapter the pass asked for less urgently than the source was told (listening moved
    /// to another book, and only the download still wants it) is a download's again: the
    /// request that made it more ends, and the read goes on with what was made so far.
    func dropUnwantedChapterReads() {
        for (key, read) in chapterReads where read.isOverdue {
            guard let wanted = wantedChapters[key] else {
                read.task.cancel()
                read.grace.cancel()
                read.boost?.cancel()
                chapterReads[key] = nil
                continue
            }
            if wanted < read.urgency {
                // Only `.background` is less than what a second request is made for.
                read.boost?.cancel()
                chapterReads[key]?.boost = nil
                chapterReads[key]?.urgency = .background
            }
        }
        readChapters = readChapters.filter { wantedChapters[$0.key] != nil }
        wantedChapters = [:]
    }
}
