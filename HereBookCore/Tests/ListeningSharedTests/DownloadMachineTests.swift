import CoreModel
import Foundation
import Testing
import TTSPlanning
@testable import ListeningShared

/// design-3 §4.3 and §5.1–5.4: every transition of the downloads' state machine, the task
/// states, the ordered stop, the hybrid run rule and the queue.
@Suite struct DownloadMachineTests {
    typealias Effect = DownloadMachine.Effect

    let a = DownloadID(rawValue: "a")
    let b = DownloadID(rawValue: "b")
    let c = DownloadID(rawValue: "c")

    /// The ordered stop's six steps with a task to complete.
    func orderedStop(_ write: Effect, _ task: Effect) -> [Effect] {
        [.beginUIKitTask, .raiseStopFlag, write, task, .settle, .endUIKitTask]
    }

    /// A machine in the foreground with `a` running (and `b`, `c` queued when asked).
    func running(_ ids: [DownloadID] = [DownloadID(rawValue: "a")], task: DownloadMachine.TaskState = .none) -> DownloadMachine {
        var machine = DownloadMachine(task: task, isForeground: true)
        for id in ids {
            _ = machine.handle(.download(id, bookID: "book-\(id.rawValue)"))
        }
        // Settle the submission the first tap made.
        switch task {
        case .none: _ = machine.handle(.submission(.failed))
        case .pending(let identifier): _ = machine.handle(.submission(.pending(identifier)))
        case .attached:
            _ = machine.handle(.submission(.pending("t")))
            _ = machine.handle(.taskAttached)
        }
        return machine
    }

    // MARK: Taps

    @Test func downloadJoinsTheQueueAndSubmitsOnlyFromNone() {
        var machine = DownloadMachine(isForeground: true)
        #expect(machine.handle(.download(a, bookID: "x")) == [.clearStopFlag, .pushDemand, .submitTask])
        #expect(machine.entry(a)?.state == .active)
        #expect(machine.running == a)
        // A second download while the first submission is out: queued, no second submission.
        #expect(machine.handle(.download(b, bookID: "y")) == [])
        #expect(machine.activity(of: b) == .queued)
        #expect(machine.handle(.submission(.pending("t1"))) == [])
        #expect(machine.task == .pending("t1"))
        #expect(machine.handle(.download(c, bookID: "z")) == [])
        // The same id twice changes nothing.
        #expect(machine.handle(.download(a, bookID: "x")) == [])
    }

    @Test func pauseIsAnOrderedStopAndTheNextStarts() {
        var machine = running([a, b], task: .attached)
        let effects = machine.handle(.pause(a))
        #expect(effects == [
            .beginUIKitTask, .raiseStopFlag, .write([a]), .settle, .endUIKitTask, .clearStopFlag, .pushDemand,
            .updateTaskTitle(.downloading(b)),
        ])
        #expect(machine.entry(a)?.state == .paused)
        #expect(machine.entry(a)?.pauseReason == .user)
        #expect(machine.running == b)
        #expect(machine.task == .attached)
        // The last one: the attached task ends with success.
        let last = machine.handle(.pause(b))
        #expect(Array(last.prefix(6)) == orderedStop(.write([b]), .completeTask(success: true, title: nil)))
        #expect(last.last == .pushDemand)
        #expect(machine.task == .none)
        #expect(machine.running == nil)
    }

    @Test func pausingTheLastCancelsAPendingRequest() {
        var machine = running(task: .pending("t1"))
        let effects = machine.handle(.pause(a))
        #expect(Array(effects.prefix(6)) == orderedStop(.write([a]), .cancelPendingTask("t1")))
        #expect(machine.task == .none)
    }

    @Test func pausingAQueuedDownloadOnlyWritesIt() {
        var machine = running([a, b])
        #expect(machine.handle(.pause(b)) == [.write([b])])
        #expect(machine.running == a)
    }

    @Test func resumeGoesToTheBackWithoutPreempting() {
        var machine = running([a, b])
        _ = machine.handle(.pause(a))
        #expect(machine.running == b)
        let effects = machine.handle(.resume(a))
        #expect(effects == [.write([a]), .removePausedNotification, .submitTask])
        #expect(machine.running == b)
        #expect(machine.activity(of: a) == .queued)
        #expect(machine.entry(a)!.sortOrder > machine.entry(b)!.sortOrder)
        // Resume while active: nothing.
        #expect(machine.handle(.resume(a)) == [])
    }

    @Test func resumeOfTheOnlyDownloadStartsIt() {
        var machine = running()
        _ = machine.handle(.pause(a))
        #expect(machine.handle(.resume(a)) == [.write([a]), .removePausedNotification, .clearStopFlag, .pushDemand, .submitTask])
    }

    @Test func downloadNextMovesBehindTheRunningOne() {
        var machine = running([a, b, c])
        #expect(machine.queue.map(\.id) == [a, b, c])
        let effects = machine.handle(.downloadNext(c))
        #expect(machine.queue.map(\.id) == [a, c, b])
        #expect(machine.running == a)
        #expect(effects.count == 1)
        guard case .write(let ids) = effects.first else {
            Issue.record("download next writes the new order")
            return
        }
        #expect(Set(ids) == [c, b])
        // Not for the running one.
        #expect(machine.handle(.downloadNext(a)) == [])
    }

    @Test func aRefusedRequestIsAskedAgainOnTheNextOpen() {
        // Decision 97: no button; a refused request is asked again when HereBook comes to
        // the foreground, and a later one that goes through clears the line.
        for refusal in [DownloadMachine.Submission.unavailable, .failed] {
            var machine = DownloadMachine(isForeground: true)
            _ = machine.handle(.download(a, bookID: "x"))
            _ = machine.handle(.submission(refusal))
            #expect(machine.backgroundUnavailable)
            #expect(machine.task == .none)
            #expect(machine.handle(.foregroundEntered) == [.submitTask])
            // While the request is out, nothing more is asked.
            #expect(machine.handle(.foregroundEntered) == [])
            #expect(machine.handle(.submission(.pending("t"))) == [])
            #expect(!machine.backgroundUnavailable)
            #expect(machine.task == .pending("t"))
            #expect(machine.handle(.foregroundEntered) == [])
        }
    }

    // MARK: Launch and the hybrid run rule

    @Test func launchPausesEveryActiveDownloadAsAppClosed() {
        var machine = DownloadMachine(entries: [
            .init(id: a, bookID: "x", state: .active, sortOrder: 0),
            .init(id: b, bookID: "x", state: .active, sortOrder: 1),
            .init(id: c, bookID: "y", state: .paused, pauseReason: .user, sortOrder: 2),
        ])
        #expect(machine.handle(.launch) == [.write([a, b])])
        #expect(machine.entry(a)?.pauseReason == .appClosed)
        #expect(machine.entry(b)?.pauseReason == .appClosed)
        #expect(machine.entry(c)?.pauseReason == .user)
        #expect(machine.running == nil)
    }

    @Test func theForegroundContinuesAppClosedAndStoppedInBackgroundOnly() {
        var machine = DownloadMachine(entries: [
            .init(id: a, bookID: "x", state: .paused, pauseReason: .appClosed, sortOrder: 0),
            .init(id: b, bookID: "x", state: .paused, pauseReason: .stoppedInBackground, pauseDetail: .offline, sortOrder: 1),
            .init(id: c, bookID: "y", state: .paused, pauseReason: .user, sortOrder: 2),
            .init(id: DownloadID(rawValue: "d"), bookID: "y", state: .paused, pauseReason: .storage, sortOrder: 3),
            .init(id: DownloadID(rawValue: "e"), bookID: "y", state: .paused, pauseReason: .failed, sortOrder: 4),
        ])
        let effects = machine.handle(.foregroundEntered)
        // Background time is asked for at once (decision 97).
        #expect(effects == [.write([a, b]), .removePausedNotification, .clearStopFlag, .pushDemand, .submitTask])
        #expect(machine.queue.map(\.id) == [a, b])
        #expect(machine.entry(b)?.pauseDetail == nil)
        #expect(machine.entry(c)?.state == .paused)
        // Again, with the request out: nothing more.
        #expect(machine.handle(.foregroundEntered) == [])
    }

    // MARK: The background

    @Test func leavingWithNoTaskStopsAtOnce() {
        var machine = running([a, b])
        let effects = machine.handle(.enteredBackground)
        #expect(effects == [.beginUIKitTask, .raiseStopFlag, .write([a, b]), .settle, .endUIKitTask, .pushDemand,
                            .notifyPaused(running: a, othersWaiting: 1)])
        #expect(machine.entries.allSatisfy { $0.pauseReason == .stoppedInBackground })
        // It continues on the next open.
        #expect(machine.handle(.foregroundEntered).contains(.pushDemand))
        #expect(machine.running == a)
    }

    @Test func aDownloadContinuedOnOpenNotifiesWhenItStops() {
        // Continued on open, its request for background time refused: leaving stops it, and
        // the paused notification says so (decision 97: every download wants the background).
        var machine = DownloadMachine(entries: [.init(id: a, bookID: "x", state: .paused, pauseReason: .appClosed, sortOrder: 0)])
        _ = machine.handle(.foregroundEntered)
        _ = machine.handle(.submission(.failed))
        let effects = machine.handle(.enteredBackground)
        #expect(effects.contains(.notifyPaused(running: a, othersWaiting: 0)))
        #expect(machine.entry(a)?.pauseReason == .stoppedInBackground)
    }

    @Test func audioPlayingKeepsTheDownloadRunningInTheBackground() {
        var machine = running()
        _ = machine.handle(.audioPlaying(true))
        #expect(machine.handle(.enteredBackground) == [])
        #expect(machine.running == a)
        // Audio stops: at the coordinator's pause-grace end it stops like leaving with no task.
        let effects = machine.handle(.audioStoppedInBackground)
        #expect(effects.prefix(3) == [.beginUIKitTask, .raiseStopFlag, .write([a])])
        #expect(machine.entry(a)?.pauseReason == .stoppedInBackground)
    }

    @Test func aPendingTaskGetsItsGraceThenALateAttachContinues() {
        var machine = running(task: .pending("t1"))
        #expect(machine.handle(.enteredBackground) == [.startPendingGrace])
        #expect(machine.running == a)
        // The handler did not come within 15 s: paused, awaiting the task, request kept.
        let stop = machine.handle(.backgroundGraceEnded)
        #expect(stop.prefix(5) == [.beginUIKitTask, .raiseStopFlag, .write([a]), .settle, .endUIKitTask])
        #expect(machine.entry(a)?.awaitingTask == true)
        #expect(machine.task == .pending("t1"))
        #expect(stop.contains(.notifyPaused(running: a, othersWaiting: 0)))
        // iOS attaches it later, in the background.
        let attach = machine.handle(.taskAttached)
        #expect(attach == [.write([a]), .removePausedNotification, .clearStopFlag, .pushDemand,
                           .updateTaskTitle(.downloading(a)), .reportProgress])
        #expect(machine.running == a)
        #expect(machine.task == .attached)
    }

    @Test func aHandlerWithNothingToRunFinishesAtOnce() {
        var machine = running(task: .pending("t1"))
        _ = machine.handle(.pause(a))
        #expect(machine.handle(.taskAttached) == [.completeTask(success: true, title: nil)])
        #expect(machine.task == .none)
        // A submission settling after the queue emptied is canceled.
        var other = DownloadMachine(isForeground: true)
        _ = other.handle(.download(a, bookID: "x"))
        _ = other.handle(.pause(a))
        #expect(other.handle(.submission(.pending("late"))) == [.cancelPendingTask("late")])
    }

    @Test func attachingWhileRunningReportsProgress() {
        var machine = running(task: .pending("t1"))
        #expect(machine.handle(.taskAttached) == [.updateTaskTitle(.downloading(a)), .reportProgress])
        #expect(machine.handle(.pieceStored(a)) == [.checkpoint(a), .reportProgress])
    }

    @Test func expiryInTheBackgroundWithNoAudioPauses() {
        var machine = running([a, b], task: .attached)
        _ = machine.handle(.enteredBackground)
        let effects = machine.handle(.taskExpired)
        #expect(Array(effects.prefix(6)) == orderedStop(.write([a, b]), .completeTask(success: false, title: nil)))
        #expect(effects.contains(.notifyPaused(running: a, othersWaiting: 1)))
        #expect(machine.entries.allSatisfy { $0.state == .paused && $0.pauseReason == .stoppedInBackground })
        #expect(machine.task == .none)
    }

    @Test func expiryInTheForegroundOrWhilePlayingOnlyDetaches() {
        // In the foreground a new task is asked for at once (decision 97).
        var foreground = running(task: .attached)
        #expect(foreground.handle(.taskExpired)
            == [.completeTask(success: false, title: nil), .clearStopFlag, .endUIKitTask, .submitTask])
        #expect(foreground.running == a)
        #expect(foreground.task == .none)

        var playing = running(task: .attached)
        _ = playing.handle(.audioPlaying(true))
        _ = playing.handle(.enteredBackground)
        #expect(playing.handle(.taskExpired) == [.completeTask(success: false, title: nil), .clearStopFlag, .endUIKitTask])
        #expect(playing.running == a)
    }

    @Test func theBackgroundLimitsStopWithThePausedTitle() {
        var machine = running(task: .attached)
        _ = machine.handle(.enteredBackground)
        let effects = machine.handle(.backgroundLimit(.offline))
        #expect(Array(effects.prefix(6)) == orderedStop(
            .write([a]), .completeTask(success: false, title: .pausedOpenHereBook(.noInternet))))
        #expect(machine.entry(a)?.pauseDetail == .offline)
        #expect(effects.last == .notifyPaused(running: a, othersWaiting: 0))
        // Not in the foreground, not while playing.
        var foreground = running(task: .attached)
        #expect(foreground.handle(.backgroundLimit(nil)) == [])
    }

    @Test func playingWithoutProgressEndsTheTaskButKeepsRunning() {
        var machine = running(task: .attached)
        _ = machine.handle(.audioPlaying(true))
        _ = machine.handle(.enteredBackground)
        #expect(machine.handle(.playingWithoutProgress) == [.completeTask(success: true, title: .downloadingWhileListening)])
        #expect(machine.running == a)
        #expect(machine.task == .none)
    }

    // MARK: Progress, top-up, finish

    @Test func coveredWithTopUpExtendsThenFinishedStartsTheNext() {
        var machine = running([a, b], task: .attached)
        #expect(machine.handle(.rangeCovered(a, .extend(characters: 900))) == [.writeEnd(a), .pushDemand])
        #expect(machine.running == a)
        #expect(machine.handle(.rangeCovered(a, .finish)) == [
            .write([a]), .clearStopFlag, .pushDemand, .updateTaskTitle(.downloading(b)),
        ])
        #expect(machine.entry(a)?.state == .finished)
        // The last: the task ends with the Downloaded title; a notification only when not open.
        _ = machine.handle(.enteredBackground)
        let effects = machine.handle(.rangeCovered(b, .finish))
        #expect(effects == [.write([b]), .pushDemand, .completeTask(success: true, title: .downloaded(b)), .notifyDownloaded(b)])
        #expect(machine.task == .none)
    }

    @Test func finishingCancelsAPendingRequest() {
        var machine = running(task: .pending("t1"))
        #expect(machine.handle(.rangeCovered(a, .finish)) == [.write([a]), .pushDemand, .cancelPendingTask("t1")])
    }

    @Test func aVoiceSwitchIsWrittenBeforeThePush() {
        var machine = running()
        #expect(machine.handle(.voiceSwitched(a, .quota)) == [.writeVoice(a), .pushDemand])
        #expect(machine.handle(.voiceSwitched(b, .busy)) == [])
    }

    @Test func failedCheckpointsPauseForStorageOrFailure() {
        var full = running()
        let effects = full.handle(.checkpointFailed(a, diskFull: true))
        #expect(effects.prefix(3) == [.beginUIKitTask, .raiseStopFlag, .write([a])])
        #expect(full.entry(a)?.pauseReason == .storage)
        var other = running()
        _ = other.handle(.checkpointFailed(a, diskFull: false))
        #expect(other.entry(a)?.pauseReason == .failed)
        // Neither continues by itself.
        #expect(other.handle(.foregroundEntered) == [])
    }

    @Test func waitsShowAsTheActivity() {
        var machine = running([a, b])
        #expect(machine.activity(of: a) == .running)
        #expect(machine.handle(.waitChanged(a, .wifi)) == [])
        #expect(machine.activity(of: a) == .waiting(.wifi))
        #expect(machine.activity(of: b) == .queued)
        _ = machine.handle(.waitChanged(a, nil))
        #expect(machine.activity(of: a) == .running)
        #expect(machine.activity(of: c) == nil)
    }

    // MARK: Cancel and delete

    @Test func cancelKeepingEndsAfterTheFurthestStoredPiece() {
        var machine = running([a, b], task: .attached)
        let effects = machine.handle(.cancel(a, keep: true))
        #expect(effects == [
            .beginUIKitTask, .raiseStopFlag, .write([a]), .settle, .writeKeptEnd(a), .endUIKitTask, .clearStopFlag,
            .pushDemand, .updateTaskTitle(.downloading(b)),
        ])
        #expect(machine.entry(a)?.state == .finished)
        // A paused one: no stop needed; the last active one cancels a pending request.
        var paused = running(task: .pending("t1"))
        _ = paused.handle(.pause(a))
        #expect(paused.handle(.cancel(a, keep: true)) == [.writeKeptEnd(a)])
        // The end: after the furthest stored piece within the range, not the cursor (C10).
        let start = TextPosition(chapterIndex: 1, utf16Offset: 0)
        let end = TextPosition(chapterIndex: 5, utf16Offset: 0)
        let ends = [TextPosition(chapterIndex: 2, utf16Offset: 300), TextPosition(chapterIndex: 3, utf16Offset: 40),
                    TextPosition(chapterIndex: 9, utf16Offset: 0)]
        #expect(DownloadMachine.keptEnd(start: start, end: end, storedPieceEnds: ends) == end)
        #expect(DownloadMachine.keptEnd(start: start, end: end, storedPieceEnds: Array(ends.prefix(2)))
            == TextPosition(chapterIndex: 3, utf16Offset: 40))
        #expect(DownloadMachine.keptEnd(start: start, end: end, storedPieceEnds: []) == start)
    }

    @Test func deleteIsAnOrderedStopThatReleasesTheAudio() {
        var machine = running(task: .attached)
        let effects = machine.handle(.delete(a))
        #expect(effects == [
            .beginUIKitTask, .raiseStopFlag, .deleteRows(a), .completeTask(success: true, title: nil), .settle,
            .releaseAudio(a), .endUIKitTask, .pushDemand, .removeDownloadedNotification(a),
        ])
        #expect(machine.entry(a) == nil)
        #expect(machine.task == .none)
        // Cancel deleting the downloaded part is the same.
        var other = running(task: .attached)
        #expect(other.handle(.cancel(a, keep: false)) == effects)
        // A finished one: no stop.
        var finished = running()
        _ = finished.handle(.rangeCovered(a, .finish))
        #expect(finished.handle(.delete(a)) == [.deleteRows(a), .releaseAudio(a), .removeDownloadedNotification(a)])
    }

    @Test func downloadMissingPartsRunsAFinishedDownloadAgain() {
        var machine = running()
        _ = machine.handle(.rangeCovered(a, .finish))
        let effects = machine.handle(.downloadMissingParts(a))
        #expect(effects == [.write([a]), .clearStopFlag, .pushDemand, .submitTask])
        #expect(machine.running == a)
        #expect(machine.handle(.downloadMissingParts(a)) == [])
    }

    @Test func deletingABookRemovesItsDownloads() {
        var machine = running([a, b])
        let effects = machine.handle(.bookDeleted("book-a"))
        #expect(effects.contains(.deleteRows(a)))
        #expect(effects.contains(.releaseAudio(a)))
        #expect(machine.entry(a) == nil)
        #expect(machine.running == b)
    }

    @Test func eventsThatDontApplyChangeNothing() {
        var machine = running()
        let before = machine
        #expect(machine.handle(.resume(a)) == [])
        #expect(machine.handle(.pause(c)) == [])
        #expect(machine.handle(.delete(c)) == [])
        #expect(machine.handle(.cancel(c, keep: true)) == [])
        #expect(machine.handle(.pieceStored(c)) == [])
        #expect(machine.handle(.rangeCovered(c, .finish)) == [])
        #expect(machine.handle(.taskExpired) == [])
        #expect(machine.handle(.playingWithoutProgress) == [])
        #expect(machine.handle(.backgroundGraceEnded) == [])
        #expect(machine == before)
        _ = machine.handle(.rangeCovered(a, .finish))
        #expect(machine.handle(.pause(a)) == [])
        #expect(machine.handle(.resume(a)) == [])
        // A finished download is deleted, not canceled.
        #expect(machine.handle(.cancel(a, keep: false)) == [])
    }

    @Test func entriesNormalizeTheirPauseFields() {
        let active = DownloadMachine.Entry(id: a, bookID: "x", state: .active, pauseReason: .user, pauseDetail: .wifi, sortOrder: 0)
        #expect(active.pauseReason == nil && active.pauseDetail == nil)
        let paused = DownloadMachine.Entry(id: a, bookID: "x", state: .paused, sortOrder: 0)
        #expect(paused.pauseReason == .user)
    }
}

/// design-3 §6.5: the failover candidates, and the demand and wait words.
@Suite struct DownloadFailoverAndDemandTests {
    typealias Candidate = DownloadFailover.Candidate

    @Test func candidatesPassOverKeySpeedTriedAndLanguage() {
        let configs = [
            Candidate(configID: "xiaoxiao", keyFingerprint: "k1", voiceName: "zh-CN-XiaoxiaoNeural"),
            Candidate(configID: "sameKey", keyFingerprint: "k1", voiceName: "zh-CN-YunxiNeural"),
            Candidate(configID: "fixed", keyFingerprint: "k2", voiceName: "zh-CN-Xiaoxiao:DragonHDLatestNeural", isFixedSpeed: true),
            Candidate(configID: "english", keyFingerprint: "k3", voiceName: "en-US-AvaNeural"),
            Candidate(
                configID: "multilingual", keyFingerprint: "k4", voiceName: "en-US-AndrewMultilingualNeural",
                hasMonthlyAllowance: false, isBilled: true),
            Candidate(configID: "off", keyFingerprint: "k5", voiceName: "zh-CN-YunyangNeural", isUsable: false),
            Candidate(configID: "yunxi", keyFingerprint: "k6", voiceName: "zh-CN-YunxiNeural"),
        ]
        let next = DownloadFailover.candidates(
            configs, jobSpeed: 1.25, failedKeys: ["k1"], tried: ["xiaoxiao"], bookLanguage: "zh-Hans")
        #expect(next.map(\.configID) == ["multilingual", "yunxi"])
        #expect(DownloadFailover.firstBilled(in: next)?.configID == "multilingual")
        // At 1x a Fixed Speed voice can take over.
        #expect(DownloadFailover.candidates(configs, jobSpeed: 1, failedKeys: ["k1"], tried: [], bookLanguage: "zh")
            .map(\.configID) == ["fixed", "multilingual", "yunxi"])
        // A book with no language keeps every language.
        #expect(DownloadFailover.candidates(configs, jobSpeed: 1, failedKeys: [], tried: [], bookLanguage: nil).count == 6)
        // The language rule: the primary subtags.
        #expect(configs[3].speaks(bookLanguage: "en-GB"))
        #expect(!configs[3].speaks(bookLanguage: "zh-CN"))
        #expect(Candidate(configID: "s", keyFingerprint: "k", voiceName: "zh-CN-XiaoxiaoNeural", hasSecondaryLocales: true)
            .speaks(bookLanguage: "ja"))
        #expect(Candidate(configID: "odd", keyFingerprint: "k", voiceName: "custom").speaks(bookLanguage: "zh"))
        #expect(configs[0].locale == "zh-CN")
        #expect(Candidate(configID: "odd", keyFingerprint: "k", voiceName: "custom").locale == nil)
        #expect(DownloadFailover.firstBilled(in: Array(configs.prefix(2))) == nil)
    }

    /// Rule 3: a voice takes over only when it makes the job speed. Past 2x only an
    /// OpenAI-compatible voice (0.25x-4x) can; a Fixed Speed voice only at 1x.
    @Test func aCandidateMustMakeTheJobSpeed() {
        let configs = [
            Candidate(configID: "azure", keyFingerprint: "k1", voiceName: "zh-CN-XiaoxiaoNeural"),
            Candidate(configID: "server", keyFingerprint: "k2", voiceName: "alloy", speedRange: 0.25...4),
            Candidate(configID: "fixed", keyFingerprint: "k3", voiceName: "kokoro", isFixedSpeed: true, speedRange: 0.25...4),
        ]
        func at(_ speed: Double) -> [String] {
            DownloadFailover.candidates(configs, jobSpeed: speed, failedKeys: [], tried: [], bookLanguage: "zh").map(\.configID)
        }
        #expect(at(3) == ["server"])
        #expect(at(0.25) == ["server"])
        #expect(at(2) == ["azure", "server"])
        #expect(at(1) == ["azure", "server", "fixed"])
        #expect(Candidate(configID: "c", keyFingerprint: "k", voiceName: "v").speedRange == 0.5...2)
    }

    /// The billing warning names a billed voice: no monthly allowance on a key. A voice
    /// with no allowance whose server takes no key bills no one.
    @Test func onlyABilledVoiceIsWarnedAbout() {
        let keyless = Candidate(configID: "local", keyFingerprint: "k1", voiceName: "alloy", hasMonthlyAllowance: false)
        let paid = Candidate(
            configID: "paid", keyFingerprint: "k2", voiceName: "alloy", hasMonthlyAllowance: false, isBilled: true)
        #expect(DownloadFailover.firstBilled(in: [keyless]) == nil)
        #expect(DownloadFailover.firstBilled(in: [keyless, paid])?.configID == "paid")
    }

    @Test func aDemandHoldsItsVoicesAndClampsItsCursor() {
        let start = TextPosition(chapterIndex: 1, utf16Offset: 10)
        let end = TextPosition(chapterIndex: 4, utf16Offset: 0)
        let starting = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", outputFormat: "mp3", serverRate: "1.20")
        let failover = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-YunxiNeural", outputFormat: "mp3", serverRate: "1.20")
        let voice = DownloadVoice(
            configID: "c2", displayName: "Yunxi", synthesis: "{}", fingerprint: failover,
            from: TextPosition(chapterIndex: 2, utf16Offset: 0), reason: .quota)
        let demand = DownloadDemand(
            id: DownloadID(rawValue: "d"), bookID: "b", start: start, end: end,
            cursor: TextPosition(chapterIndex: 0, utf16Offset: 0), speaksChapterTitles: true, skipsFrontMatter: true,
            voice: voice, speed: 1.2, fingerprints: [starting], allowsCellular: false)
        #expect(demand.cursor == start)
        #expect(demand.fingerprints == [starting, failover])
        #expect(demand.hold == DownloadHold(bookID: "b", fingerprints: [starting, failover], start: start, end: end))
        #expect(!demand.isTaskAttached && !demand.isInBackground)
    }

    @Test func waitsHaveShortReasons() {
        #expect(DownloadWait.offline.shortReason == .noInternet)
        #expect(DownloadWait.wifi.shortReason == .waitingForWiFi)
        #expect(DownloadWait.rateLimited.shortReason == .serviceBusy)
        #expect(DownloadWait.quota.shortReason == .freeCharactersUsedUp)
        #expect(DownloadWait.storage.shortReason == .notEnoughStorage)
        #expect(DownloadWait.satellite.shortReason == .weakConnection)
        #expect(DownloadWait.unreliable.shortReason == .connectionUnreliable)
        #expect(DownloadWait.voiceRemoved.shortReason == .voiceUnavailable)
        #expect(DownloadWait.locked.shortReason == .waitingForUnlock)
        // Stored as `download.pauseDetail`.
        #expect(DownloadWait(rawValue: "rateLimited") == .rateLimited)
    }

    @Test func theStopFlag() {
        let flag = DownloadStopFlag()
        #expect(!flag.isRaised)
        flag.raise()
        #expect(flag.isRaised)
        flag.clear()
        #expect(!flag.isRaised)
    }
}
