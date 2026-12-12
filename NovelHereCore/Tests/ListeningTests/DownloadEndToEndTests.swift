import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Storage
import Testing
import TTSPlanning
@testable import Listening

/// Downloads end to end over the real modules (design-3 §12, `DownloadEndToEndTests`): the
/// runner, the scheduler's download pass, the store and retention, with the scripted
/// network. Every scenario that touches stored audio checks that no text is bought twice
/// and no held piece is evicted.
@MainActor
@Suite(.serialized)
struct DownloadEndToEndTests {
    /// A rig with the config, the consent and the test book.
    private func ready() async throws -> (ServicesRig, BookRecord) {
        let rig = ServicesRig()
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        await rig.services.sceneBecameActive()
        await rig.settle()
        return (rig, book)
    }

    /// The text of the requests that went out, by chapter and range, to find any bought twice.
    private func boughtTwice(_ rig: ServicesRig) throws -> [String] {
        try rig.storeProblems()
    }

    @Test func aDownloadBuysItsRangeAndStopsWithNothingPlayed() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let end = TextPosition(chapterIndex: 1, utf16Offset: 0)
        let id = try await rig.startDownload(book, end: end)

        #expect(await rig.runUntilFinished(id, limit: 300))
        let row = try #require(try await rig.download(id))
        #expect(row.state == .finished)
        #expect(row.doneCharacters > 0)
        #expect(row.countedCharacters > 0)
        #expect(rig.snapshot.state != .playing)
        #expect(rig.session.activations == 0)
        // Every request is the download's, at most the config's request size.
        var summaries = rig.services.configs().makeAsyncIterator()
        let size = try #require(await summaries.next()?.first).requestSize
        #expect(!rig.cloud.requests.isEmpty)
        #expect(rig.cloud.requests.allSatisfy { $0.request.text.count <= size })
        // The range is covered: the held pieces reach its end, and nothing overlaps.
        let held = try await rig.heldPieces(id)
        #expect(!held.isEmpty)
        #expect(try boughtTwice(rig).isEmpty)
        let records = await rig.services.downloadRunner.current
        #expect(records.running == nil)
        #expect(rig.stopFlag.isRaised == false)
    }

    @Test func retentionAndRemovingTheVoiceNeverTouchHeldAudio() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book, end: TextPosition(chapterIndex: 1, utf16Offset: 0))
        #expect(await rig.runUntilFinished(id, limit: 300))
        let held = Set(try await rig.heldPieces(id).map(\.id))
        #expect(!held.isEmpty)

        // A size cap far below what is stored, and a long while for retention to run.
        var buffer = rig.services.pushedSettings?.buffer ?? ListeningSettings.buffer.defaultValue
        buffer.sizeCapBytes = 1
        buffer.behind = .audioMinutes(0)
        try await rig.services.update(ListeningSettings.buffer, to: buffer)
        await rig.run(for: 130, step: 5)
        #expect(Set(try await rig.heldPieces(id).map(\.id)) == held)

        // Removing the voice's audio (the editor's Delete…) keeps it too.
        let voice = try #require(try await rig.download(id)?.voices.first?.fingerprint)
        await rig.services.discardAudio(ofVoices: [voice])
        #expect(Set(try await rig.heldPieces(id).map(\.id)) == held)
        // A voice or speed change afterward deletes nothing either.
        try await rig.services.saveAzureVoice(id: TestContent.configID, AzureVoiceChanges(speed: 1.5))
        await rig.run(for: 65, step: 5)
        #expect(Set(try await rig.heldPieces(id).map(\.id)) == held)
        #expect(try await rig.download(id)?.state == .finished)
    }

    /// PLAN §9, decision 121: a change of the book's text replacements moves the shown text
    /// and may split its chapters into other sentences, but a download's range and its
    /// pieces are in the stored text, which does not move: the download stays finished,
    /// holds every piece it held, and nothing is bought for it again.
    @Test func aFinishedDownloadStaysFinishedAfterATextRule() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book, end: TextPosition(chapterIndex: 1, utf16Offset: 0))
        #expect(await rig.runUntilFinished(id, limit: 300))
        let row = try #require(try await rig.download(id))
        #expect(row.state == .finished)
        let held = Set(try await rig.heldPieces(id).map(\.id))
        #expect(!held.isEmpty)
        let requests = rig.cloud.requests.count
        let before = try await rig.chapter(0, of: book.id)

        // Every 故乡 of the book becomes two sentences' worth of other text.
        let rule = ReplacementRule(pattern: "故乡", replacement: "老家。那里", scope: .displayAndTTS, bookID: book.id)
        try await rig.services.commitRuleChange(.save(rule))
        let after = try await rig.chapter(0, of: book.id)
        #expect(after.text != before.text)
        #expect(after.sentences.count > before.sentences.count)
        #expect(after.textHash == before.textHash)
        await rig.run(for: 65, step: 5)

        let now = try #require(try await rig.download(id))
        #expect(now.state == .finished)
        #expect(now.start == row.start)
        #expect(now.end == row.end)
        #expect(now.cursor == row.cursor)
        #expect(now.doneCharacters == row.doneCharacters)
        #expect(now.totalCharacters == row.totalCharacters)
        #expect(Set(try await rig.heldPieces(id).map(\.id)) == held)
        #expect(rig.cloud.requests.count == requests)
        let running = await rig.services.downloadRunner.current
        #expect(running.running == nil)

        // The rule goes again: still finished, still every piece.
        try await rig.services.commitRuleChange(.remove(id: rule.id))
        await rig.run(for: 65, step: 5)
        #expect(try await rig.download(id)?.state == .finished)
        #expect(Set(try await rig.heldPieces(id).map(\.id)) == held)
        #expect(rig.cloud.requests.count == requests)
    }

    @Test func deleteRemovesOnlyWhatNoOtherDownloadHolds() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let first = try await rig.startDownload(book, end: TextPosition(chapterIndex: 2, utf16Offset: 0))
        #expect(await rig.runUntilFinished(first, limit: 400))
        // The second covers chapter 1 only: the first already bought it, so it buys nothing.
        let requests = rig.cloud.requests.count
        let second = try await rig.startDownload(
            book, start: TextPosition(chapterIndex: 1, utf16Offset: 0), end: TextPosition(chapterIndex: 2, utf16Offset: 0))
        #expect(await rig.runUntilFinished(second, limit: 60))
        #expect(rig.cloud.requests.count == requests)
        let shared = Set(try await rig.heldPieces(second).map(\.id))
        let all = Set(try await rig.heldPieces(first).map(\.id))
        #expect(!shared.isEmpty)
        #expect(shared.isSubset(of: all))
        let chapter = ChapterKey(bookID: book.id, chapterIndex: 0)
        _ = await rig.services.scheduler.chapterAudio(for: chapter)

        await rig.services.deleteDownload(first)
        await rig.run(until: { await rig.services.downloadRunner.pendingTails == 0 }, limit: 30)
        #expect(try await rig.download(first) == nil)
        let left = Set(try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }.map(\.id))
        // The second download's audio stays; the rest of the first's is gone.
        #expect(shared.isSubset(of: left))
        #expect(all.subtracting(shared).isDisjoint(with: left))
        // The scheduler no longer offers a removed piece to playback.
        let audio = try #require(await rig.services.scheduler.chapterAudio(for: chapter))
        #expect(Set(audio.voices.flatMap { $0.coverage.pieces.map(\.id) }).isSubset(of: left))
        #expect(Set(try await rig.heldPieces(second).map(\.id)) == shared)
        #expect(try rig.storeProblems().isEmpty)
    }

    @Test func cancelKeepingEndsAfterTheFurthestStoredPiece() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book)
        await rig.run(until: { (try? await rig.heldPieces(id).count) ?? 0 >= 2 }, limit: 120)
        let pieces = try await rig.heldPieces(id)
        #expect(pieces.count >= 2)

        await rig.services.cancelDownload(id, keepingAudio: true)
        // The end is written once the responses in flight settled (the stop's tail).
        await rig.run(until: { await rig.services.downloadRunner.pendingTails == 0 }, limit: 60)
        let row = try #require(try await rig.download(id))
        #expect(row.state == .finished)
        let stored = try await rig.heldPieces(id)
        let furthest = try #require(stored.map {
            TextPosition(chapterIndex: $0.chapterIndex, utf16Offset: $0.utf16Range.upperBound)
        }.max())
        #expect(row.end == furthest, "end \(row.end) furthest \(furthest) pieces \(stored.map { "\($0.chapterIndex):\($0.utf16Range)" })")
        // Nothing paid for lost its hold, and nothing more is bought.
        #expect(Set(stored.map(\.id)).isSuperset(of: Set(pieces.map(\.id))))
        let requests = rig.cloud.requests.count
        await rig.run(for: 30, step: 1)
        #expect(rig.cloud.requests.count == requests)
    }

    @Test func cancelDeletingRemovesTheRowsAndTheAudio() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book)
        await rig.run(until: { (try? await rig.heldPieces(id).count) ?? 0 >= 2 }, limit: 120)
        let pieces = Set(try await rig.heldPieces(id).map(\.id))

        await rig.services.cancelDownload(id, keepingAudio: false)
        await rig.run(until: { await rig.services.downloadRunner.pendingTails == 0 }, limit: 60)
        #expect(try await rig.download(id) == nil)
        let left = Set(try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }.map(\.id))
        #expect(pieces.isDisjoint(with: left))
        let requests = rig.cloud.requests.count
        await rig.run(for: 30, step: 1)
        #expect(rig.cloud.requests.count == requests)
        #expect(rig.backgroundTasks.openCount == 0)
    }

    @Test func twoDownloadsRunOneAfterTheOtherInQueueOrder() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let first = try await rig.startDownload(book, end: TextPosition(chapterIndex: 1, utf16Offset: 0))
        let second = try await rig.startDownload(
            book, start: TextPosition(chapterIndex: 3, utf16Offset: 0), end: TextPosition(chapterIndex: 4, utf16Offset: 0))
        var machine = await rig.services.downloadRunner.current
        #expect(machine.running == first)
        #expect(machine.activity(of: second) == .queued)
        // While the first runs, nothing of the second's range is bought.
        await rig.run(for: 5, step: 0.5)
        #expect(try await rig.heldPieces(second).isEmpty)

        #expect(await rig.runUntilFinished(first, limit: 300))
        machine = await rig.services.downloadRunner.current
        #expect(machine.running == second)
        #expect(await rig.runUntilFinished(second, limit: 300))
        #expect(!(try await rig.heldPieces(second)).isEmpty)
        #expect(try rig.storeProblems().isEmpty)
    }

    @Test func pauseSendsNothingAndResumeBuysOnlyTheHoles() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book, end: TextPosition(chapterIndex: 2, utf16Offset: 0))
        await rig.run(until: { (try? await rig.heldPieces(id).count) ?? 0 >= 2 }, limit: 120)
        await rig.services.pauseDownload(id)
        await rig.run(for: 15, step: 0.5)
        let row = try #require(try await rig.download(id))
        #expect(row.state == .paused)
        #expect(row.pauseReason == .user)
        let requests = rig.cloud.requests.count
        await rig.run(for: 60, step: 1)
        #expect(rig.cloud.requests.count == requests)

        await rig.services.resumeDownload(id)
        #expect(await rig.runUntilFinished(id, limit: 300))
        #expect(try rig.storeProblems().isEmpty)
        #expect(rig.continued.requests == 2)
    }

    @Test func theRecordsFollowTheDownload() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        var records = rig.services.downloads().makeAsyncIterator()
        _ = await records.next()
        let id = try await rig.startDownload(book, end: TextPosition(chapterIndex: 1, utf16Offset: 0))
        var seen: DownloadRecord?
        for _ in 0..<20 {
            seen = await records.next()?.first { $0.id == id }
            if seen != nil { break }
        }
        let record = try #require(seen)
        #expect(record.bookID == book.id)
        #expect(record.state == .active)
        #expect(await rig.runUntilFinished(id, limit: 300))
        await rig.settle()
        var finished: DownloadRecord?
        for _ in 0..<40 {
            finished = await records.next()?.first { $0.id == id }
            if finished?.state == .finished { break }
        }
        #expect(finished?.state == .finished)
        #expect(finished?.matchesCurrentSettings == true)

        // Another speed for the voice: the record says at once that it no longer matches.
        try await rig.services.saveAzureVoice(id: TestContent.configID, AzureVoiceChanges(speed: 1.5))
        await rig.settle()
        var changed: DownloadRecord?
        for _ in 0..<40 {
            changed = await records.next()?.first { $0.id == id }
            if changed?.matchesCurrentSettings == false { break }
        }
        #expect(changed?.matchesCurrentSettings == false)
    }

    // MARK: - Through the API (the planner's plan and range)

    @Test func theAPIPlansStartsAndCapsADownload() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        NovelHereServices.downloadCapCharacters = 300
        defer { NovelHereServices.downloadCapCharacters = nil }
        rig.notifier.set(.notDetermined)
        guard case .ready(let plan) = await rig.services.downloadPlan(bookID: book.id) else {
            Issue.record("no plan")
            return
        }
        #expect(plan.downloadsAhead == 0)
        let id = try await rig.services.startDownload(plan, hours: 1, allowsCellular: false, notify: true)
        await rig.settle()
        // Notify Me asked for permission once.
        #expect(rig.notifier.requested == 1)
        let row = try #require(try await rig.download(id))
        #expect(row.totalCharacters >= 300)
        #expect(row.totalCharacters < 600)
        #expect(row.voices.map(\.reason) == [.start])
        #expect(row.voices.first?.fingerprint == plan.voice.fingerprint)
        // A capped range is never topped up to the hour asked for (the quota guard).
        #expect(row.requestedSeconds == nil)
        #expect(row.allowsCellular == false)
        #expect(await rig.runUntilFinished(id, limit: 120))
        let bought = rig.cloud.requests.reduce(0) { $0 + $1.request.text.count }
        #expect(bought <= row.totalCharacters + 10)
        guard case .ready(let next) = await rig.services.downloadPlan(bookID: book.id) else {
            Issue.record("no second plan")
            return
        }
        #expect(next.downloadsAhead == 0)

        // A paused download is not ahead of a new one: nothing waits for it.
        let paused = try await rig.services.startDownload(next, hours: 1, allowsCellular: false, notify: false)
        await rig.services.pauseDownload(paused)
        await rig.settle()
        guard case .ready(let third) = await rig.services.downloadPlan(bookID: book.id) else {
            Issue.record("no third plan")
            return
        }
        #expect(third.downloadsAhead == 0)
    }

    @Test func aShortfallExtendsTheRangeAtMostTwice() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let end = TextPosition(chapterIndex: 0, utf16Offset: 300)
        // Asked for ten minutes; the first range holds far less audio.
        let id = try await rig.startDownload(book, end: end, requestedSeconds: 600)
        #expect(await rig.runUntilFinished(id, limit: 600))
        let row = try #require(try await rig.download(id))
        #expect(row.topUps >= 1)
        #expect(row.topUps <= DownloadTopUp.maxSteps)
        #expect(row.end > end)
        #expect(try rig.storeProblems().isEmpty)
    }

    @Test func aVoiceTurnedOffOffersAnotherVoiceOnTheSameKey() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        try await rig.importConfig(id: "nh-test-azure-yunxi", voice: "zh-CN-YunxiNeural")
        let id = try await rig.startDownload(book)
        await rig.run(until: { (try? await rig.heldPieces(id).count) ?? 0 >= 1 }, limit: 120)

        try await rig.services.setConfigEnabled(false, id: TestContent.configID)
        await rig.settle()
        var records = rig.services.downloads().makeAsyncIterator()
        var offered: DownloadFailover.Candidate?
        for _ in 0..<40 {
            offered = await records.next()?.first { $0.id == id }?.continueCandidate
            if offered != nil { break }
        }
        #expect(offered?.configID == "nh-test-azure-yunxi")
    }

    @Test func continueWithAnotherVoiceAfterTheConfigIsRemoved() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        try await rig.importConfig(
            id: "nh-test-azure-yunxi", voice: "zh-CN-YunxiNeural", key: "placeholder-second-key-for-novelhere")
        let id = try await rig.startDownload(book)
        await rig.run(until: { (try? await rig.heldPieces(id).count) ?? 0 >= 1 }, limit: 120)

        try await rig.services.removeConfig(id: TestContent.configID)
        await rig.run(for: 5, step: 0.5)
        let requests = rig.cloud.requests.count
        await rig.run(for: 20, step: 1)
        #expect(rig.cloud.requests.count == requests)

        #expect(await rig.services.continueDownload(id, with: "nh-test-azure-yunxi"))
        await rig.settle()
        let row = try #require(try await rig.download(id))
        #expect(row.voices.map(\.reason) == [.start, .manual])
        #expect(row.voices.last?.configID == "nh-test-azure-yunxi")
        #expect(row.voices.last?.fingerprint.voice == "zh-CN-YunxiNeural")
        #expect(await rig.runUntilFinished(id, limit: 600))
        let held = try await rig.heldPieces(id)
        #expect(held.contains { $0.fingerprint.voice == "zh-CN-YunxiNeural" })
        #expect(rig.cloud.requests.dropFirst(requests).allSatisfy { $0.request.config.voice == "zh-CN-YunxiNeural" })
    }

    /// Decision 115: "Continue with %@" is a tap, so a download running with no background
    /// task asks for one; the runner's own move to another voice (here: its key is
    /// rejected) asks for nothing.
    @Test func onlyContinueWithAnotherVoiceAsksForBackgroundTime() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let second = "nh-test-azure-yunxi"
        let third = "nh-test-azure-yunyang"
        try await rig.importConfig(id: second, voice: "zh-CN-YunxiNeural", key: "placeholder-second-key-for-novelhere")
        try await rig.importConfig(id: third, voice: "zh-CN-YunyangNeural", key: "placeholder-third-key-for-novelhere")
        let id = try await rig.startDownload(book)
        #expect(rig.continued.requests == 1)
        // Its task attaches and expires while NovelHere is open: it goes on with no task.
        _ = try #require(rig.continued.attach())
        await rig.settle()
        let bridge = await rig.backgroundTasks.begin(onExpiration: {})
        rig.continued.expire(bridge: bridge)
        await rig.settle()
        #expect(await rig.run(until: { (try? await rig.heldPieces(id).count) ?? 0 >= 1 }, limit: 120))
        #expect(await rig.services.downloadRunner.current.task == .none)

        // Its key is rejected: the runner moves it to another voice by itself.
        rig.cloud.holdAnswers(true)
        #expect(await rig.run(until: { rig.cloud.requests.contains { !$0.answered } }, limit: 60))
        for index in rig.cloud.requests.indices where !rig.cloud.requests[index].answered {
            rig.cloud.refuse(index, status: 401)
        }
        rig.cloud.holdAnswers(false)
        await rig.settle()
        #expect(await rig.run(until: { (try? await rig.download(id))?.voices.count == 2 }, limit: 60))
        let moved = try #require(try await rig.download(id))
        #expect(moved.voices.map(\.reason) == [.start, .rejected])
        #expect(rig.continued.requests == 1)
        #expect(await rig.services.downloadRunner.current.task == .none)

        // Continue with the voice it was not moved to: a tap, so it asks.
        let other = moved.voices.last?.configID == second ? third : second
        #expect(await rig.services.continueDownload(id, with: other))
        await rig.settle()
        #expect(rig.continued.requests == 2)
        #expect(await rig.services.downloadRunner.current.task == .pending("com.chriszhong.NovelHere.buffer.test-2"))
        let row = try #require(try await rig.download(id))
        #expect(row.voices.map(\.reason) == [.start, .rejected, .manual])
        #expect(row.voices.last?.configID == other)
    }

    @Test func offlineTheDownloadPlaysWithNoRequest() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book, end: TextPosition(chapterIndex: 1, utf16Offset: 0))
        #expect(await rig.runUntilFinished(id, limit: 300))
        let requests = rig.cloud.requests.count
        let checks = rig.cloud.checks.count

        await rig.report(.noPath)
        // With truly no path iOS refuses the checks a command forces before a packet leaves.
        rig.cloud.setChecksPass(false)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 20)
        #expect(rig.snapshot.state == .playing)
        #expect(rig.cloud.requests.count == requests)
        // No text; only the checks the open and the Play force even when the report says
        // no path (PLAN 6.7 rule 1), which iOS refuses with truly no path.
        #expect(rig.cloud.checks.count <= checks + 2)
        #expect(rig.sentWithoutPath.allSatisfy { $0.hasPrefix("check") })
    }

    @Test func aResponseArrivingAfterDeleteIsKeptAsOrdinaryAudio() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book)
        rig.cloud.holdAnswers(true)
        await rig.run(until: { await !rig.services.scheduler.downloadInFlightProgress().isEmpty }, limit: 30)
        #expect(try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }.isEmpty)

        await rig.services.deleteDownload(id)
        #expect(try await rig.download(id) == nil)
        // The stop waits for the response; it arrives and is stored, held by nothing.
        #expect(await rig.services.downloadRunner.pendingTails == 1)
        rig.cloud.holdAnswers(false)
        await rig.run(until: { await rig.services.downloadRunner.pendingTails == 0 }, limit: 40)
        let stored = try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }
        #expect(!stored.isEmpty)
        #expect(rig.backgroundTasks.openCount == 0)
        let requests = rig.cloud.requests.count
        await rig.run(for: 20, step: 1)
        #expect(rig.cloud.requests.count == requests)
    }

    /// A stored piece assembles the records once: the change of the table its checkpoint
    /// makes echoes the runner's own write, which the assembly after the piece already saw.
    @Test func aStoredPieceAssemblesTheRecordsOnce() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book)
        let before = await rig.services.downloadRunner.assemblies
        #expect(await rig.runUntilFinished(id, limit: 300))
        await rig.run(for: 2)
        await rig.services.downloadRunner.idle()
        let pieces = try await rig.heldPieces(id).count
        let assemblies = await rig.services.downloadRunner.assemblies - before
        #expect(pieces >= 4)
        #expect(assemblies <= pieces + 6)
    }

    /// Deleting a running download releases its audio only once the responses in flight
    /// settled; a download of the same range started meanwhile holds that audio by then, and
    /// keeps it.
    @Test func aDownloadStartedWhileADeleteSettlesKeepsTheAudioItHolds() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let first = try await rig.startDownload(book)
        await rig.run(until: { ((try? await rig.heldPieces(first).count) ?? 0) >= 2 }, limit: 120)
        rig.cloud.holdAnswers(true)
        await rig.run(until: { await !rig.services.scheduler.downloadInFlightProgress().isEmpty }, limit: 30)
        let boughtByFirst = Set(try await rig.heldPieces(first).map(\.id))
        #expect(boughtByFirst.count >= 2)

        await rig.services.deleteDownload(first)
        #expect(await rig.services.downloadRunner.pendingTails == 1)
        let second = try await rig.startDownload(book)
        let heldBySecond = Set(try await rig.heldPieces(second).map(\.id))
        #expect(!heldBySecond.intersection(boughtByFirst).isEmpty)

        rig.cloud.holdAnswers(false)
        await rig.run(until: { await rig.services.downloadRunner.pendingTails == 0 }, limit: 40)
        let remaining = Set(try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }.map(\.id))
        #expect(heldBySecond.intersection(boughtByFirst).subtracting(remaining).isEmpty)
    }
}
