import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Storage
import Synchronization
import Testing
import TTSPlanning
@testable import Listening

/// The download runner across kills, the background and the background task (design-3 §12,
/// `DownloadRelaunchTests`): continue on open, the ordered stop, the limits, late attach,
/// expiry with the process alive, failed checkpoints and the notifications.
@MainActor
@Suite(.serialized)
struct DownloadRelaunchTests {
    private func ready(_ rig: ServicesRig = ServicesRig()) async throws -> (ServicesRig, BookRecord) {
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        await rig.services.sceneBecameActive()
        await rig.settle()
        return (rig, book)
    }

    private func state(_ rig: ServicesRig, _ id: DownloadID) async throws -> (DownloadState?, DownloadPauseReason?) {
        let row = try await rig.download(id)
        return (row?.state, row?.pauseReason)
    }

    /// The download's record as the screens get it now.
    private func record(_ rig: ServicesRig, _ id: DownloadID) async throws -> DownloadRecord {
        let records = await rig.services.makeDownloadRecords(
            try await rig.services.database.downloads.all(), machine: await rig.services.downloadRunner.current)
        return try #require(records.first { $0.id == id })
    }

    // MARK: - Kill and relaunch

    @Test func aKilledDownloadContinuesWhenTheSceneIsActiveAndBuysNothingTwice() async throws {
        let (rig, book) = try await ready()
        let id = try await rig.startDownload(book, end: TextPosition(chapterIndex: 2, utf16Offset: 0))
        await rig.run(until: { (try? await rig.heldPieces(id).count) ?? 0 >= 2 }, limit: 120)
        let before = Set(try await rig.heldPieces(id).map(\.id))
        // Killed here.

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch(consenting: false)
        #expect(try await state(next, id) == (.paused, .appClosed))
        // A launch in the background sends nothing.
        await next.run(for: 20, step: 1)
        #expect(next.cloud.requests.isEmpty)

        await next.services.sceneBecameActive()
        await next.settle()
        #expect(try await state(next, id).0 == .active)
        // It continues in the foreground; opening the app is not a tap that asks for
        // background time (decision 115).
        #expect(next.continued.requests == 0)
        #expect(await next.services.downloadRunner.current.task == .none)
        #expect(await next.runUntilFinished(id, limit: 300))
        let after = Set(try await next.heldPieces(id).map(\.id))
        #expect(before.isSubset(of: after))
        #expect(try next.storeProblems().isEmpty)
    }

    @Test func aDownloadThePersonPausedStaysPausedAfterARelaunch() async throws {
        let (rig, book) = try await ready()
        let id = try await rig.startDownload(book)
        await rig.run(until: { (try? await rig.heldPieces(id).count) ?? 0 >= 1 }, limit: 120)
        await rig.services.pauseDownload(id)
        await rig.settle()

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch(consenting: false)
        await next.services.sceneBecameActive()
        await next.run(for: 10, step: 1)
        #expect(try await state(next, id) == (.paused, .user))
        #expect(next.cloud.requests.isEmpty)
    }

    @Test func launchRetentionRunsAfterTheHoldsAreRead() async throws {
        let (rig, book) = try await ready()
        let id = try await rig.startDownload(book, end: TextPosition(chapterIndex: 1, utf16Offset: 0))
        #expect(await rig.runUntilFinished(id, limit: 300))
        let held = Set(try await rig.heldPieces(id).map(\.id))
        var buffer = rig.services.pushedSettings?.buffer ?? ListeningSettings.buffer.defaultValue
        buffer.sizeCapBytes = 1
        buffer.behind = .audioMinutes(0)
        try await rig.services.update(ListeningSettings.buffer, to: buffer)

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch(consenting: false)
        #expect(Set(try await next.heldPieces(id).map(\.id)) == held)
    }

    // MARK: - The background

    @Test func leavingWithNoBackgroundTaskPausesAndContinuesOnReturn() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        rig.continued.answer(.unavailable)
        let (_, book) = try await ready(rig)
        let id = try await rig.startDownload(book)
        #expect(await rig.services.downloadRunner.current.backgroundUnavailable)

        await rig.services.handle(.enteredBackground)
        await rig.settle()
        #expect(try await state(rig, id) == (.paused, .stoppedInBackground))
        #expect(rig.stopFlag.isRaised)
        let requests = rig.cloud.requests.count
        await rig.run(for: 30, step: 1)
        #expect(rig.cloud.requests.count == requests)
        #expect(rig.backgroundTasks.openCount == 0)

        await rig.services.handle(.enteredForeground)
        await rig.settle()
        #expect(try await state(rig, id).0 == .active)
        #expect(rig.notifier.removed.contains(DownloadNotification.pausedIdentifier))
        // The return asks for nothing; only the Download tap asked (decision 115).
        #expect(rig.continued.requests == 1)
    }

    /// Owner question 21: the rest of the book before anything of it is stored has no whole
    /// to count against, so the card and the paused notification say it has not started
    /// downloading instead of "0 min of 0 min".
    @Test func theRestOfTheBookBeforeAnythingIsStoredHasNotStarted() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        rig.cloud.holdAnswers(true)
        let id = try await rig.startDownload(book)
        let task = try #require(rig.continued.attach())
        await rig.settle()
        #expect(task.subtitles.last == "Hasn't started downloading")

        await rig.services.handle(.enteredBackground)
        await rig.settle()
        let bridge = await rig.backgroundTasks.begin(onExpiration: {})
        rig.continued.expire(bridge: bridge)
        await rig.settle()
        await rig.run(until: { await rig.services.downloadRunner.pendingTails == 0 }, limit: 40)
        #expect(try await state(rig, id) == (.paused, .stoppedInBackground))
        let body = try #require(rig.notifier.posted.first?.body)
        #expect(body.hasSuffix("hasn't started downloading. Open NovelHere to continue."), "\(body)")
    }

    @Test func anExpiryInTheBackgroundPausesWithTheOrderedStop() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book)
        let task = try #require(rig.continued.attach())
        await rig.settle()
        #expect(await rig.services.downloadRunner.current.task == .attached)
        #expect(task.titles.isEmpty == false)

        await rig.services.handle(.enteredBackground)
        await rig.settle()
        rig.effects.clear()
        let bridge = await rig.backgroundTasks.begin(onExpiration: {})
        rig.continued.expire(bridge: bridge)
        await rig.settle()
        await rig.run(until: { await rig.services.downloadRunner.pendingTails == 0 }, limit: 40)
        #expect(try await state(rig, id) == (.paused, .stoppedInBackground))
        #expect(task.finished == false)
        let log = rig.effects.all
        let begun = try #require(log.firstIndex(of: "beginUIKitTask"))
        let completed = try #require(log.firstIndex(of: "setTaskCompleted(false)"))
        let ended = try #require(log.lastIndex(of: "endUIKitTask"))
        #expect(begun < completed && completed < ended, "\(log)")
        #expect(rig.backgroundTasks.openCount == 0)
        // The person had asked for background time: one paused notification.
        #expect(rig.notifier.posted.map(\.identifier) == [DownloadNotification.pausedIdentifier])
    }

    /// Decision 115: a download the system stopped in the background (an expiry, or Cancel
    /// on the progress card, which the app can't tell apart) continues on every return in
    /// the foreground only, and gets background time again only from a tap.
    @Test func aDownloadTheSystemStoppedAsksAgainOnlyAfterATap() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book)
        _ = try #require(rig.continued.attach())
        await rig.settle()
        #expect(try await record(rig, id).runsOnlyWhileOpen == false)
        await rig.services.handle(.enteredBackground)
        await rig.settle()
        let bridge = await rig.backgroundTasks.begin(onExpiration: {})
        rig.continued.expire(bridge: bridge)
        await rig.settle()
        await rig.run(until: { await rig.services.downloadRunner.pendingTails == 0 }, limit: 40)
        #expect(try await state(rig, id) == (.paused, .stoppedInBackground))

        for _ in 0..<2 {
            await rig.services.handle(.enteredForeground)
            await rig.settle()
            #expect(try await state(rig, id).0 == .active)
            #expect(await rig.services.downloadRunner.current.task == .none)
            // "Keeps going while NovelHere is open." shows under it.
            #expect(try await record(rig, id).runsOnlyWhileOpen)
            await rig.services.handle(.enteredBackground)
            await rig.settle()
            await rig.run(until: { await rig.services.downloadRunner.pendingTails == 0 }, limit: 40)
            #expect(try await state(rig, id) == (.paused, .stoppedInBackground))
        }
        #expect(rig.continued.requests == 1)
        // Only the expiry posted "Download paused"; leaving again said nothing new.
        #expect(rig.notifier.posted.filter { $0.identifier == DownloadNotification.pausedIdentifier }.count == 1)

        // The person resumes it: that tap asks.
        await rig.services.handle(.enteredForeground)
        await rig.settle()
        await rig.services.pauseDownload(id)
        await rig.services.resumeDownload(id)
        await rig.settle()
        #expect(rig.continued.requests == 2)
        #expect(await rig.services.downloadRunner.current.task == .pending("com.chriszhong.NovelHere.buffer.test-2"))
        #expect(try await record(rig, id).runsOnlyWhileOpen == false)
    }

    /// Decision 115: Keep Downloading in Background, under a download continued on open,
    /// asks for background time exactly once per tap and never without one; it hides while
    /// the request is out or the task is attached, and after a refusal only "Keeps going
    /// while NovelHere is open." shows.
    @Test func keepDownloadingInBackgroundAsksOncePerTap() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book, end: TextPosition(chapterIndex: 2, utf16Offset: 0))
        await rig.run(until: { (try? await rig.heldPieces(id).count) ?? 0 >= 1 }, limit: 120)
        // Killed here.

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch(consenting: false)
        // Answers are held so the download is still running at the end.
        next.cloud.holdAnswers(true)
        await next.services.sceneBecameActive()
        await next.settle()
        #expect(try await state(next, id).0 == .active)
        #expect(try await record(next, id).runsOnlyWhileOpen)
        #expect(try await record(next, id).offersBackgroundTime)
        // Opening, leaving and coming back never ask.
        await next.run(for: 5, step: 1)
        await next.services.handle(.enteredBackground)
        await next.settle()
        await next.run(until: { await next.services.downloadRunner.pendingTails == 0 }, limit: 40)
        await next.services.handle(.enteredForeground)
        await next.settle()
        #expect(next.continued.requests == 0)
        #expect(try await record(next, id).offersBackgroundTime)

        // The tap asks once; the button hides while the request is out, and another call
        // (a second tap that slipped through) asks for nothing.
        await next.services.keepDownloadingInBackground()
        await next.settle()
        #expect(next.continued.requests == 1)
        #expect(await next.services.downloadRunner.current.task == .pending("com.chriszhong.NovelHere.buffer.test-1"))
        #expect(try await record(next, id).offersBackgroundTime == false)
        #expect(try await record(next, id).runsOnlyWhileOpen == false)
        await next.services.keepDownloadingInBackground()
        await next.settle()
        #expect(next.continued.requests == 1)

        // Attached: still hidden; the task expires in the foreground and it is back, with no
        // new request until the next tap.
        _ = try #require(next.continued.attach())
        await next.settle()
        #expect(try await record(next, id).offersBackgroundTime == false)
        let bridge = await next.backgroundTasks.begin(onExpiration: {})
        next.continued.expire(bridge: bridge)
        await next.settle()
        #expect(try await state(next, id).0 == .active)
        #expect(try await record(next, id).offersBackgroundTime)
        await next.run(for: 5, step: 1)
        #expect(next.continued.requests == 1)

        // Refused: the line alone, and the download keeps going while NovelHere is open.
        next.continued.answer(.unavailable)
        await next.services.keepDownloadingInBackground()
        await next.settle()
        #expect(next.continued.requests == 2)
        #expect(await next.services.downloadRunner.current.backgroundUnavailable)
        #expect(try await record(next, id).offersBackgroundTime == false)
        #expect(try await record(next, id).runsOnlyWhileOpen)
        await next.services.handle(.enteredBackground)
        await next.settle()
        await next.run(until: { await next.services.downloadRunner.pendingTails == 0 }, limit: 40)
        await next.services.handle(.enteredForeground)
        await next.settle()
        #expect(next.continued.requests == 2)
    }

    @Test func anExpiryInTheForegroundOnlyDetachesTheTask() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book)
        let task = try #require(rig.continued.attach())
        await rig.settle()

        let bridge = await rig.backgroundTasks.begin(onExpiration: {})
        rig.continued.expire(bridge: bridge)
        await rig.settle()
        #expect(try await state(rig, id).0 == .active)
        #expect(task.finished == false)
        // No new task is asked for: the download goes on in the foreground until a tap
        // (decision 115).
        let machine = await rig.services.downloadRunner.current
        #expect(rig.continued.requests == 1)
        #expect(machine.task == .none)
        #expect(rig.stopFlag.isRaised == false)
        #expect(rig.backgroundTasks.openCount == 0)
        // It keeps buying.
        let stored = try await rig.heldPieces(id).count
        await rig.run(until: { (try? await rig.heldPieces(id).count) ?? 0 > stored }, limit: 60)
        #expect(try await rig.heldPieces(id).count > stored)
        #expect(rig.notifier.posted.isEmpty)
    }

    @Test func aLaterTaskStartsItsProgressAtZero() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book)
        let first = try #require(rig.continued.attach())
        await rig.settle()
        await rig.run(until: { first.reports.contains { $0.completed > 0 } }, limit: 60)
        #expect(first.reports.contains { $0.completed > 0 })

        // The first task expires in the foreground; the next one, asked for by a tap (Pause,
        // then Resume; decision 115), starts from nothing, as the runner counts again from zero.
        let bridge = await rig.backgroundTasks.begin(onExpiration: {})
        rig.continued.expire(bridge: bridge)
        await rig.settle()
        #expect(rig.continued.requests == 1)
        await rig.services.pauseDownload(id)
        await rig.services.resumeDownload(id)
        await rig.settle()
        #expect(rig.continued.requests == 2)
        let second = try #require(rig.continued.attach())
        await rig.settle()
        let opening = try #require(second.reports.first)
        #expect(opening.completed == 0 && opening.total == 0)
        #expect(try await state(rig, id).0 == .active)
    }

    @Test func theSoftLimitStopsAQuietDownloadInTheBackground() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book)
        let task = try #require(rig.continued.attach())
        await rig.settle()
        await rig.report(.noPath)
        await rig.services.handle(.enteredBackground)
        await rig.settle()
        rig.effects.clear()

        await rig.run(for: 18, step: 1)
        #expect(try await state(rig, id).0 == .active)
        await rig.run(until: { (try? await state(rig, id).0) == .paused }, limit: 10, step: 0.5)
        let row = try #require(try await rig.download(id))
        #expect(row.pauseReason == .stoppedInBackground)
        #expect(row.pauseDetail == DownloadWait.offline.rawValue)
        #expect(task.finished == false)
        #expect(task.titles.last == PlainDownloadWording().pausedTitle())
        let log = rig.effects.all
        #expect((log.firstIndex(of: "beginUIKitTask") ?? .max) < (log.firstIndex(of: "setTaskCompleted(false)") ?? -1), "\(log)")
    }

    @Test func aSlowServerKeepsTheDownloadGoingInTheBackground() async throws {
        // Decision 97: a server that answers only once the whole piece is made sends no byte
        // for a long time. The request in flight moves the task's progress on every tick, so
        // the background limits don't stop the download.
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book)
        let task = try #require(rig.continued.attach())
        await rig.settle()
        rig.cloud.holdAnswers(true)
        await rig.run(until: { await !rig.services.scheduler.downloadInFlightProgress().isEmpty }, limit: 30)
        await rig.services.handle(.enteredBackground)
        await rig.settle()
        let before = task.reports.count

        await rig.run(for: 90, step: 1)
        #expect(try await state(rig, id).0 == .active)
        #expect(task.finished == nil)
        let reports = Array(task.reports.dropFirst(before))
        #expect(reports.count >= 40)
        #expect(zip(reports, reports.dropFirst()).allSatisfy { $0.completed < $1.completed && $1.completed <= $1.total })

        // The answers come: the download goes on storing.
        let stored = try await rig.heldPieces(id).count
        rig.cloud.holdAnswers(false)
        await rig.run(until: { (try? await rig.heldPieces(id).count) ?? 0 > stored }, limit: 60)
        #expect(try await rig.heldPieces(id).count > stored)
        #expect(try await state(rig, id).0 == .active)
    }

    @Test func withAudioPlayingTheTaskEndsAsDownloadingWhileYouListen() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 2)
        let id = try await rig.startDownload(book, start: TextPosition(chapterIndex: 3, utf16Offset: 0))
        let task = try #require(rig.continued.attach())
        await rig.settle()
        await rig.services.handle(.enteredBackground)
        await rig.settle()
        // A slow answer keeps the task (decision 97): its request moves the progress on.
        rig.cloud.holdAnswers(true)
        await rig.run(for: 25, step: 1)
        #expect(task.finished == nil)
        // Nothing can be sent for the download for a while, audio keeps playing.
        await rig.report(.noPath)
        rig.cloud.holdAnswers(false)
        await rig.run(for: 25, step: 1)
        #expect(task.finished == true)
        #expect(task.titles.last == PlainDownloadWording().downloadingWhileListeningTitle())
        #expect(try await state(rig, id).0 == .active)
    }

    // MARK: - The pending task

    @Test func aTaskThatAttachesAfterTheGracePauseContinuesTheDownload() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book)
        #expect(await rig.services.downloadRunner.current.task != .none)
        await rig.services.handle(.enteredBackground)
        await rig.settle()
        // The pending task's grace: the download goes on for 15 s, then pauses.
        #expect(try await state(rig, id).0 == .active)
        await rig.run(for: 16, step: 1)
        #expect(try await state(rig, id) == (.paused, .stoppedInBackground))
        await rig.run(until: { await rig.services.downloadRunner.pendingTails == 0 }, limit: 30)
        #expect(rig.backgroundTasks.openCount == 0)

        _ = rig.continued.attach()
        await rig.settle()
        #expect(try await state(rig, id).0 == .active)
        #expect(await rig.services.downloadRunner.current.task == .attached)
    }

    @Test func aTaskThatAttachesAfterPauseFindsNothingAndFinishes() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book)
        await rig.services.pauseDownload(id)
        await rig.settle()
        #expect(rig.continued.canceled.count == 1)

        let task = try #require(rig.continued.attach())
        await rig.settle()
        #expect(task.finished == true)
        #expect(try await state(rig, id) == (.paused, .user))
    }

    @Test func pauseWithATaskIsAnOrderedStopThatEndsItWithSuccess() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book)
        let task = try #require(rig.continued.attach())
        await rig.settle()
        rig.effects.clear()
        await rig.services.pauseDownload(id)
        await rig.run(until: { await rig.services.downloadRunner.pendingTails == 0 }, limit: 30)
        #expect(task.finished == true)
        let log = rig.effects.all
        #expect(log.first == "beginUIKitTask", "\(log)")
        #expect((log.firstIndex(of: "setTaskCompleted(true)") ?? -1) > 0)
        #expect(log.last == "endUIKitTask")
    }

    // MARK: - The table and the launch's writes

    /// A read of the downloads table fails (a voice row that cannot be read), which ends
    /// Storage's observation: the runner takes it up again once the row reads, so the
    /// download of a book deleted afterward leaves the queue.
    @Test func theRunnerFollowsTheTableAgainAfterAReadFails() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book, end: TextPosition(chapterIndex: 1, utf16Offset: 0))
        await rig.services.pauseDownload(id)
        await rig.run(until: { await rig.services.downloadRunner.pendingTails == 0 }, limit: 30)
        let format = try ObservationTests.value("SELECT voiceFormat FROM downloadVoice", in: rig)
        try ObservationTests.execute("UPDATE downloadVoice SET voiceFormat = NULL", in: rig)
        // A write of the observation's own connection makes it read the damaged row.
        try await rig.database.downloads.moveToBack(id: id)
        await rig.run(for: 1)
        try ObservationTests.execute("UPDATE downloadVoice SET voiceFormat = '\(format)'", in: rig)
        rig.services.storage.retake()
        await rig.run(for: 1)

        try await rig.services.deleteBook(id: book.id)
        await rig.run(for: 2)
        #expect(try await rig.download(id) == nil)
        #expect(await rig.services.downloadRunner.current.entry(id) == nil)
    }

    /// The launch writes every active download paused(appClosed) before the runner starts;
    /// when that write failed, the runner writes it, so the rows say what the machine does.
    @Test func theRunnerWritesThePauseOfTheLaunch() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book)
        #expect(try await state(rig, id).0 == .active)
        await rig.services.downloadRunner.stop()

        let runner = DownloadRunner(dependencies(rig, store: rig.database.downloads), rows: try await rig.database.downloads.all())
        await runner.start(keepAlive: AsyncStream { $0.finish() }, rowChanges: AsyncStream { $0.finish() })
        #expect(await runner.current.entry(id)?.state == .paused)
        #expect(try await state(rig, id) == (.paused, .appClosed))
        await runner.stop()
    }

    /// The launch could not read the downloads: the runner takes them at the first read
    /// that works, paused as at a launch, and continues them as the scene is active.
    @Test func rowsTheLaunchCouldNotReadAreTakenAtTheNextRead() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book, end: TextPosition(chapterIndex: 1, utf16Offset: 0))
        await rig.services.downloadRunner.stop()

        let store = UnreadableDownloadStore(rig.database.downloads)
        let runner = DownloadRunner(dependencies(rig, store: store), rows: nil)
        let (changes, change) = AsyncStream.makeStream(of: [StoredDownload].self)
        await runner.start(keepAlive: AsyncStream { $0.finish() }, rowChanges: changes)
        #expect(await runner.current.entries.isEmpty)

        store.readable = true
        change.yield([])
        await rig.run(until: { await runner.current.entry(id) != nil }, limit: 5)
        await runner.idle()
        #expect(await runner.current.entry(id)?.state == .paused)
        #expect(try await state(rig, id) == (.paused, .appClosed))

        await runner.enteredForeground()
        #expect(await runner.current.running == id)
        change.finish()
        await runner.stop()
    }

    /// What a second runner over the rig's parts depends on.
    private func dependencies(_ rig: ServicesRig, store: any DownloadStoring) -> DownloadRunner.Dependencies {
        DownloadRunner.Dependencies(
            store: store, scheduler: rig.services.scheduler, audioStore: rig.services.audioStore,
            continuedProcessing: rig.continued, backgroundTasks: rig.backgroundTasks, notifier: rig.notifier,
            stopFlag: rig.stopFlag, clock: rig.clock, hooks: NovelHereServices.downloadHooks(rig.services.downloadLink))
    }

    // MARK: - Failed checkpoints (design-3 §4.4 rule 6)

    @Test(arguments: [(StorageError.database(code: 13), DownloadPauseReason.storage), (.database(code: 1), .failed)])
    func aCheckpointThatFailsPauses(error: StorageError, reason: DownloadPauseReason) async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let store = RefusingDownloadStore(rig.database.downloads, error: error)
        await rig.services.downloadRunner.useStore(store)
        let id = try await rig.startDownload(book)
        await rig.run(until: { (try? await state(rig, id).0) == .paused }, limit: 120)
        #expect(try await state(rig, id) == (.paused, reason))
        #expect(store.refused >= 1)
        // The audio is intact, and nothing continues by itself.
        #expect(try rig.storeProblems().isEmpty)
        await rig.services.handle(.enteredBackground)
        await rig.services.handle(.enteredForeground)
        await rig.settle()
        #expect(try await state(rig, id) == (.paused, reason))
    }

    @Test func aTopUpWhoseEndCannotBeWrittenPauses() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let store = RefusingDownloadStore(rig.database.downloads, error: .database(code: 13), refusesEnd: true)
        await rig.services.downloadRunner.useStore(store)
        // Asked for ten minutes; the first range holds far less audio, so it is topped up.
        let id = try await rig.startDownload(book, end: TextPosition(chapterIndex: 0, utf16Offset: 300), requestedSeconds: 600)
        await rig.run(until: { (try? await state(rig, id).0) == .paused }, limit: 300)
        #expect(try await state(rig, id) == (.paused, .storage))
        #expect(store.refused == 1)
    }

    /// Owner question 29: a write of the downloads table is made once. A checkpoint refused
    /// once pauses the download, although the next write would have worked; nothing tries
    /// it again.
    @Test func aCheckpointIsWrittenOnceAndOneFailurePauses() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let store = RefusingDownloadStore(rig.database.downloads, error: .database(code: 1), refusals: 1)
        await rig.services.downloadRunner.useStore(store)
        let id = try await rig.startDownload(book)
        await rig.run(until: { (try? await state(rig, id).0) == .paused }, limit: 120)
        #expect(try await state(rig, id) == (.paused, .failed))
        #expect(store.refused == 1)
    }

    /// A refused count of a covered range pauses the download from outside a machine event
    /// (`covered` answers the scheduler): the records the screens show say so too.
    @Test func aCoveredCountThatFailsPausesInThePublishedRecords() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        var records = rig.services.downloads().makeAsyncIterator()
        _ = await records.next()
        let store = RefusingDownloadStore(rig.database.downloads, error: .database(code: 1), refusesCovered: true)
        await rig.services.downloadRunner.useStore(store)
        let id = try await rig.startDownload(book, end: TextPosition(chapterIndex: 0, utf16Offset: 300))
        await rig.run(until: { (try? await state(rig, id).0) == .paused }, limit: 300)
        #expect(try await state(rig, id) == (.paused, .failed))
        #expect(store.refused == 1)
        await rig.services.downloadRunner.idle()
        var seen: DownloadRecord?
        for _ in 0..<40 {
            seen = await records.next()?.first { $0.id == id }
            if seen?.state == .paused { break }
        }
        #expect(seen?.state == .paused)
        #expect(seen?.pauseReason == .failed)
    }

    // MARK: - Notifications (design-3 §5.7)

    @Test func downloadedIsPostedOnlyWhenNovelHereIsNotActive() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let first = try await rig.startDownload(book, end: TextPosition(chapterIndex: 1, utf16Offset: 0))
        #expect(await rig.runUntilFinished(first, limit: 300))
        #expect(rig.notifier.posted.isEmpty)

        let second = try await rig.startDownload(
            book, start: TextPosition(chapterIndex: 3, utf16Offset: 0), end: TextPosition(chapterIndex: 4, utf16Offset: 0))
        _ = rig.continued.attach()
        await rig.settle()
        await rig.services.handle(.enteredBackground)
        #expect(await rig.runUntilFinished(second, limit: 300))
        #expect(rig.notifier.posted.map(\.identifier) == [DownloadNotification.downloadedIdentifier(second.rawValue)])

        await rig.services.deleteDownload(second)
        await rig.run(until: { await rig.services.downloadRunner.pendingTails == 0 }, limit: 30)
        #expect(rig.notifier.removed.contains(DownloadNotification.downloadedIdentifier(second.rawValue)))
    }

    @Test func onePausedNotificationNamesTheRunningDownloadOfAQueueOfThree() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let first = try await rig.startDownload(book, end: TextPosition(chapterIndex: 1, utf16Offset: 0))
        let second = try await rig.startDownload(
            book, start: TextPosition(chapterIndex: 2, utf16Offset: 0), end: TextPosition(chapterIndex: 3, utf16Offset: 0))
        let third = try await rig.startDownload(book, start: TextPosition(chapterIndex: 4, utf16Offset: 0))
        _ = rig.continued.attach()
        await rig.settle()
        await rig.services.handle(.enteredBackground)
        await rig.settle()
        let bridge = await rig.backgroundTasks.begin(onExpiration: {})
        rig.continued.expire(bridge: bridge)
        await rig.settle()
        for id in [first, second, third] {
            #expect(try await state(rig, id) == (.paused, .stoppedInBackground))
        }
        let posted = rig.notifier.posted
        #expect(posted.count == 1)
        #expect(posted.first?.identifier == DownloadNotification.pausedIdentifier)
        #expect(posted.first?.body.contains("2 more waiting") == true)

        // Continuing on open removes it, and all three continue in queue order.
        await rig.services.handle(.enteredForeground)
        await rig.settle()
        #expect(rig.notifier.removed.contains(DownloadNotification.pausedIdentifier))
        #expect(await rig.services.downloadRunner.current.running == first)
    }

    @Test func notificationsOffPostsNothing() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        try await rig.services.update(ListeningSettings.downloadNotifications, to: false)
        let id = try await rig.startDownload(book)
        _ = rig.continued.attach()
        await rig.settle()
        await rig.services.handle(.enteredBackground)
        await rig.settle()
        let bridge = await rig.backgroundTasks.begin(onExpiration: {})
        rig.continued.expire(bridge: bridge)
        await rig.settle()
        #expect(try await state(rig, id) == (.paused, .stoppedInBackground))
        #expect(rig.notifier.posted.isEmpty)
    }
}

/// The downloads table with checkpoints (or, with `refusesEnd`, only the writes of a new
/// end; with `refusesCovered`, only the count of a covered range, its cursor at the end)
/// that fail with `error` (design-3 §4.4 rule 6), the first `refusals` of them; the ones
/// after those are written.
final class RefusingDownloadStore: DownloadStoring {
    private let inner: DownloadRepository
    private let error: StorageError
    private let refusesEnd: Bool
    private let refusesCovered: Bool
    private let refusals: Int
    private let count = Mutex(0)

    init(
        _ inner: DownloadRepository, error: StorageError, refusesEnd: Bool = false, refusesCovered: Bool = false,
        refusals: Int = .max
    ) {
        self.inner = inner
        self.error = error
        self.refusesEnd = refusesEnd
        self.refusesCovered = refusesCovered
        self.refusals = refusals
    }

    /// Counts a refusal and says to make it, while fewer than `refusals` were made.
    private func refuses() -> Bool {
        count.withLock { count in
            guard count < refusals else { return false }
            count += 1
            return true
        }
    }

    var refused: Int { count.withLock { $0 } }

    func all() async throws(StorageError) -> [StoredDownload] { try await inner.all() }

    func observe() -> AsyncStream<[StoredDownload]> { inner.observe() }

    func create(download: StoredDownload, startingVoice: StoredDownloadVoice) async throws(StorageError) -> StoredDownload {
        try await inner.create(download: download, startingVoice: startingVoice)
    }

    func checkpoint(id: DownloadID, cursor: TextPosition, doneCharacters: Int, countedDelta: Int) async throws(StorageError) {
        var refusable = !refusesEnd
        if refusesCovered {
            let row = try await inner.download(id: id)
            refusable = row.map { cursor == $0.end && doneCharacters == $0.totalCharacters } ?? false
        }
        guard refusable, refuses() else {
            return try await inner.checkpoint(id: id, cursor: cursor, doneCharacters: doneCharacters, countedDelta: countedDelta)
        }
        throw error
    }

    func addVoice(_ voice: StoredDownloadVoice, to id: DownloadID) async throws(StorageError) -> StoredDownloadVoice {
        try await inner.addVoice(voice, to: id)
    }

    func setState(id: DownloadID, state: DownloadState, reason: DownloadPauseReason?, detail: String?) async throws(StorageError) {
        try await inner.setState(id: id, state: state, reason: reason, detail: detail)
    }

    func setEnd(id: DownloadID, end: TextPosition, totalCharacters: Int, isTopUp: Bool) async throws(StorageError) {
        if refusesEnd, refuses() { throw error }
        try await inner.setEnd(id: id, end: end, totalCharacters: totalCharacters, isTopUp: isTopUp)
    }

    func moveToBack(id: DownloadID) async throws(StorageError) { try await inner.moveToBack(id: id) }

    func moveNext(id: DownloadID, after running: DownloadID?) async throws(StorageError) {
        try await inner.moveNext(id: id, after: running)
    }

    func remove(id: DownloadID) async throws(StorageError) { try await inner.remove(id: id) }
}

/// The downloads table with reads that fail until `readable` is set: a launch that could not
/// read it.
final class UnreadableDownloadStore: DownloadStoring {
    private let inner: DownloadRepository
    private let isReadable = Mutex(false)

    init(_ inner: DownloadRepository) {
        self.inner = inner
    }

    var readable: Bool {
        get { isReadable.withLock { $0 } }
        set { isReadable.withLock { $0 = newValue } }
    }

    func all() async throws(StorageError) -> [StoredDownload] {
        guard readable else { throw .database(code: 1) }
        return try await inner.all()
    }

    func observe() -> AsyncStream<[StoredDownload]> { inner.observe() }

    func create(download: StoredDownload, startingVoice: StoredDownloadVoice) async throws(StorageError) -> StoredDownload {
        try await inner.create(download: download, startingVoice: startingVoice)
    }

    func checkpoint(id: DownloadID, cursor: TextPosition, doneCharacters: Int, countedDelta: Int) async throws(StorageError) {
        try await inner.checkpoint(id: id, cursor: cursor, doneCharacters: doneCharacters, countedDelta: countedDelta)
    }

    func addVoice(_ voice: StoredDownloadVoice, to id: DownloadID) async throws(StorageError) -> StoredDownloadVoice {
        try await inner.addVoice(voice, to: id)
    }

    func setState(id: DownloadID, state: DownloadState, reason: DownloadPauseReason?, detail: String?) async throws(StorageError) {
        try await inner.setState(id: id, state: state, reason: reason, detail: detail)
    }

    func setEnd(id: DownloadID, end: TextPosition, totalCharacters: Int, isTopUp: Bool) async throws(StorageError) {
        try await inner.setEnd(id: id, end: end, totalCharacters: totalCharacters, isTopUp: isTopUp)
    }

    func moveToBack(id: DownloadID) async throws(StorageError) { try await inner.moveToBack(id: id) }

    func moveNext(id: DownloadID, after running: DownloadID?) async throws(StorageError) {
        try await inner.moveNext(id: id, after: running)
    }

    func remove(id: DownloadID) async throws(StorageError) { try await inner.remove(id: id) }
}
