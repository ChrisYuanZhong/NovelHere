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

    @Test func aRefusedRequestIsAskedAgainOnlyAtTheNextTap() {
        // Decision 115: a refused request is not asked again when NovelHere comes to the
        // foreground; the next tap that starts or resumes a download asks, and one that goes
        // through clears the line.
        for refusal in [DownloadMachine.Submission.unavailable, .failed] {
            var machine = DownloadMachine(isForeground: true)
            _ = machine.handle(.download(a, bookID: "x"))
            _ = machine.handle(.submission(refusal))
            #expect(machine.backgroundUnavailable)
            #expect(machine.task == .none)
            #expect(machine.handle(.foregroundEntered) == [])
            #expect(machine.backgroundUnavailable)
            // The next tap asks; while that request is out, nothing more is asked.
            #expect(machine.handle(.download(b, bookID: "y")) == [.submitTask])
            #expect(machine.handle(.foregroundEntered) == [])
            #expect(machine.handle(.submission(.pending("t"))) == [])
            #expect(!machine.backgroundUnavailable)
            #expect(machine.task == .pending("t"))
            #expect(machine.handle(.foregroundEntered) == [])
        }
    }

    /// Decision 115: background time is asked for only as the direct result of a tap that
    /// starts or resumes a download: Download, Resume, Download Missing Parts and Continue
    /// with another voice. Every other event, in every task state, asks for nothing.
    @Test func onlyATapThatStartsOrResumesADownloadAsksForBackgroundTime() {
        // The taps, each from the task state `none`.
        var download = DownloadMachine(isForeground: true)
        #expect(download.handle(.download(a, bookID: "x")).last == .submitTask)

        var resume = running()
        _ = resume.handle(.pause(a))
        #expect(resume.handle(.resume(a)).last == .submitTask)

        var missing = running()
        _ = missing.handle(.rangeCovered(a, .finish))
        #expect(missing.handle(.downloadMissingParts(a)).last == .submitTask)

        var continued = DownloadMachine(entries: [.init(id: a, bookID: "x", state: .paused, pauseReason: .appClosed, sortOrder: 0)])
        _ = continued.handle(.foregroundEntered)
        _ = continued.handle(.waitChanged(a, .voiceRemoved))
        #expect(continued.handle(.voiceSwitched(a, .manual)) == [.writeVoice(a), .pushDemand, .submitTask])

        // Everything else, through a day of a download's life, never asks.
        var machine = DownloadMachine(entries: [
            .init(id: a, bookID: "x", state: .paused, pauseReason: .appClosed, sortOrder: 0),
            .init(id: b, bookID: "x", state: .paused, pauseReason: .stoppedInBackground, sortOrder: 1),
            .init(id: c, bookID: "y", state: .paused, pauseReason: .user, sortOrder: 2),
        ])
        let others: [DownloadMachine.Event] = [
            .launch, .foregroundEntered, .waitChanged(a, .wifi), .waitChanged(a, nil), .pieceStored(a),
            .voiceSwitched(a, .quota), .voiceSwitched(a, .rejected), .voiceSwitched(a, .busy), .downloadNext(b),
            .audioPlaying(true), .enteredBackground, .playingWithoutProgress, .audioStoppedInBackground,
            .foregroundEntered, .backgroundGraceEnded, .taskExpired, .backgroundLimit(nil), .enteredBackground,
            .backgroundGraceEnded, .foregroundEntered, .submission(.failed), .foregroundEntered,
            .rangeCovered(a, .extend(characters: 10)), .rangeCovered(a, .finish), .checkpointFailed(b, diskFull: false),
            .foregroundEntered, .cancel(c, keep: true), .delete(a), .bookDeleted("x"), .foregroundEntered, .launch,
            .foregroundEntered,
        ]
        for event in others {
            #expect(!machine.handle(event).contains(.submitTask), "\(event)")
        }
        // With a task, attached and then expired in the foreground.
        var attached = running([a, b], task: .attached)
        for event in [DownloadMachine.Event.taskExpired, .foregroundEntered, .enteredBackground, .foregroundEntered] {
            #expect(!attached.handle(event).contains(.submitTask), "\(event)")
        }
    }

    /// Decision 115: "Continue with %@" is a tap; a voice the runner moved to by itself
    /// (quota, rejected, busy) asks for nothing.
    @Test func continueWithAnotherVoiceAsksOnlyWithNoTask() {
        var machine = DownloadMachine(entries: [
            .init(id: a, bookID: "x", state: .paused, pauseReason: .appClosed, sortOrder: 0),
            .init(id: b, bookID: "y", state: .paused, pauseReason: .user, sortOrder: 1),
        ])
        _ = machine.handle(.foregroundEntered)
        #expect(machine.handle(.voiceSwitched(a, .quota)) == [.writeVoice(a), .pushDemand])
        #expect(machine.handle(.voiceSwitched(a, .manual)) == [.writeVoice(a), .pushDemand, .submitTask])
        // The request is out: nothing more.
        #expect(machine.handle(.voiceSwitched(a, .manual)) == [.writeVoice(a), .pushDemand])
        _ = machine.handle(.submission(.pending("t")))
        #expect(machine.handle(.voiceSwitched(a, .manual)) == [.writeVoice(a), .pushDemand])
        // A paused download's voice is written without the machine (`continueDownload`).
        #expect(machine.handle(.voiceSwitched(b, .manual)) == [])
    }

    /// Decision 115: Keep Downloading in Background shows under a download that runs only
    /// while NovelHere is open. Each tap asks for background time exactly once; it hides while
    /// that request is out or a task is attached, and after a refusal only "Keeps going while
    /// NovelHere is open." shows.
    @Test func keepDownloadingInBackgroundAsksOncePerTap() {
        // Continued on open: it runs with no task, and nothing has asked.
        var machine = DownloadMachine(entries: [
            .init(id: a, bookID: "x", state: .paused, pauseReason: .appClosed, sortOrder: 0),
            .init(id: b, bookID: "y", state: .paused, pauseReason: .appClosed, sortOrder: 1),
        ])
        #expect(!machine.offersBackgroundTime)
        #expect(!machine.handle(.foregroundEntered).contains(.submitTask))
        #expect(machine.running == a)
        #expect(machine.offersBackgroundTime)

        // The tap asks once, for the whole queue, and the button hides while it is out.
        #expect(machine.handle(.keepDownloadingInBackground) == [.submitTask])
        #expect(!machine.offersBackgroundTime)
        #expect(machine.handle(.keepDownloadingInBackground) == [])
        _ = machine.handle(.submission(.pending("t")))
        #expect(!machine.offersBackgroundTime)
        #expect(machine.handle(.keepDownloadingInBackground) == [])
        _ = machine.handle(.taskAttached)
        #expect(!machine.offersBackgroundTime)
        #expect(machine.handle(.keepDownloadingInBackground) == [])

        // The task expired in the foreground: the download runs only while NovelHere is open
        // again, and the button is back; nothing asks until it is tapped.
        _ = machine.handle(.taskExpired)
        #expect(machine.task == .none)
        #expect(machine.running == a)
        #expect(machine.offersBackgroundTime)
        for event in [DownloadMachine.Event.foregroundEntered, .pieceStored(a), .waitChanged(a, .wifi), .waitChanged(a, nil)] {
            #expect(!machine.handle(event).contains(.submitTask), "\(event)")
        }
        #expect(machine.handle(.keepDownloadingInBackground) == [.submitTask])

        // Refused: only the line shows, and nothing asks again until the next tap.
        _ = machine.handle(.submission(.unavailable))
        #expect(machine.backgroundUnavailable)
        #expect(!machine.offersBackgroundTime)
        #expect(machine.handle(.foregroundEntered) == [])
        // A tap that resumes a download asks again; one that goes through brings nothing
        // back while its task holds.
        _ = machine.handle(.pause(b))
        #expect(machine.handle(.resume(b)).last == .submitTask)
        _ = machine.handle(.submission(.pending("t2")))
        #expect(!machine.backgroundUnavailable)
        #expect(!machine.offersBackgroundTime)
    }

    @Test func keepDownloadingInBackgroundNeedsARunningDownload() {
        // Nothing runs: not offered, and a tap asks for nothing.
        var idle = DownloadMachine(isForeground: true)
        #expect(!idle.offersBackgroundTime)
        #expect(idle.handle(.keepDownloadingInBackground) == [])
        var paused = DownloadMachine(entries: [.init(id: a, bookID: "x", state: .paused, pauseReason: .user, sortOrder: 0)])
        _ = paused.handle(.foregroundEntered)
        #expect(!paused.offersBackgroundTime)
        #expect(paused.handle(.keepDownloadingInBackground) == [])
        // With a task attached the download keeps going in the background already.
        var attached = running(task: .attached)
        #expect(!attached.offersBackgroundTime)
        #expect(attached.handle(.keepDownloadingInBackground) == [])
        // After the last download finished, nothing is offered.
        var finished = running()
        #expect(finished.backgroundUnavailable)
        _ = finished.handle(.rangeCovered(a, .finish))
        #expect(!finished.offersBackgroundTime)
        #expect(finished.handle(.keepDownloadingInBackground) == [])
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
        // They run in the foreground; no background time is asked for (decision 115).
        #expect(effects == [.write([a, b]), .removePausedNotification, .clearStopFlag, .pushDemand])
        #expect(machine.queue.map(\.id) == [a, b])
        #expect(machine.task == .none)
        #expect(machine.entry(b)?.pauseDetail == nil)
        #expect(machine.entry(c)?.state == .paused)
        #expect(machine.handle(.foregroundEntered) == [])
        // The next tap that resumes a download asks, for the whole queue.
        #expect(machine.handle(.resume(c)) == [.write([c]), .removePausedNotification, .submitTask])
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
        // Continued on open with no background time (decision 115): leaving stops it, and the
        // paused notification says so, once.
        var machine = DownloadMachine(entries: [.init(id: a, bookID: "x", state: .paused, pauseReason: .appClosed, sortOrder: 0)])
        _ = machine.handle(.foregroundEntered)
        let effects = machine.handle(.enteredBackground)
        #expect(effects.contains(.notifyPaused(running: a, othersWaiting: 0)))
        #expect(!effects.contains(.submitTask))
        #expect(machine.entry(a)?.pauseReason == .stoppedInBackground)
        // It continues on the next return and stops again when NovelHere is left, quietly.
        _ = machine.handle(.foregroundEntered)
        #expect(machine.running == a)
        let again = machine.handle(.enteredBackground)
        #expect(machine.entry(a)?.pauseReason == .stoppedInBackground)
        #expect(!again.contains { if case .notifyPaused = $0 { true } else { false } })
    }

    /// Decision 115: after a stop in the background posted "Download paused", the downloads
    /// continue on every return with no background time; leaving stops them again with no
    /// new notification until a tap starts or resumes a download, a task attaches, or the
    /// app is launched again.
    @Test func thePausedNotificationIsPostedOnceUntilATapOrAnAttachedTask() {
        var machine = DownloadMachine(entries: [
            .init(id: a, bookID: "x", state: .paused, pauseReason: .appClosed, sortOrder: 0),
            .init(id: b, bookID: "y", state: .paused, pauseReason: .user, sortOrder: 1),
        ])
        func posts(_ effects: [DownloadMachine.Effect]) -> Bool {
            effects.contains { if case .notifyPaused = $0 { true } else { false } }
        }
        /// NovelHere is left and opened again; true when leaving posted the notification.
        func leaveAndReturn() -> Bool {
            let effects = machine.handle(.enteredBackground)
            _ = machine.handle(.foregroundEntered)
            return posts(effects)
        }
        _ = machine.handle(.foregroundEntered)
        #expect(leaveAndReturn())
        #expect(!leaveAndReturn())
        // Opening the app, playing and an automatic voice switch are no taps.
        _ = machine.handle(.voiceSwitched(a, .quota))
        _ = machine.handle(.audioPlaying(true))
        _ = machine.handle(.audioPlaying(false))
        #expect(!leaveAndReturn())

        // A tap (Resume), even one whose request is refused, tells the next stop again.
        _ = machine.handle(.resume(b))
        _ = machine.handle(.submission(.unavailable))
        #expect(leaveAndReturn())
        #expect(!leaveAndReturn())

        // Continue with another voice is a tap too.
        _ = machine.handle(.voiceSwitched(a, .manual))
        _ = machine.handle(.submission(.failed))
        #expect(leaveAndReturn())

        // A task that attaches gives background time again: here a late one, after its grace
        // ended (told), continues the downloads, and its expiry is told too.
        _ = machine.handle(.enteredBackground)
        _ = machine.handle(.foregroundEntered)
        _ = machine.handle(.pause(a))
        _ = machine.handle(.resume(a))
        _ = machine.handle(.submission(.pending("t")))
        _ = machine.handle(.enteredBackground)
        #expect(posts(machine.handle(.backgroundGraceEnded)))
        _ = machine.handle(.taskAttached)
        #expect(machine.running != nil)
        #expect(posts(machine.handle(.taskExpired)))
        _ = machine.handle(.foregroundEntered)
        #expect(machine.running != nil)
        #expect(!leaveAndReturn())
        _ = machine.handle(.enteredBackground)

        // A new process starts afresh.
        _ = machine.handle(.launch)
        _ = machine.handle(.foregroundEntered)
        #expect(leaveAndReturn())
    }

    @Test func aDownloadTheSystemStoppedGetsNoRequestUntilATap() {
        // Decision 115: the task expires in the background, or the person taps Cancel on the
        // system's progress card (the app can't tell them apart). Every return continues the
        // download in the foreground only; the next tap that resumes one asks again.
        var machine = running([a, b], task: .attached)
        _ = machine.handle(.enteredBackground)
        _ = machine.handle(.taskExpired)
        #expect(machine.entries.allSatisfy { $0.pauseReason == .stoppedInBackground })
        for _ in 0..<2 {
            let back = machine.handle(.foregroundEntered)
            #expect(back == [.write([a, b]), .removePausedNotification, .clearStopFlag, .pushDemand])
            #expect(machine.running == a)
            #expect(machine.task == .none)
            let away = machine.handle(.enteredBackground)
            #expect(!away.contains(.submitTask))
            #expect(machine.entries.allSatisfy { $0.pauseReason == .stoppedInBackground })
            // The expiry's notification said so; leaving again posts nothing new.
            #expect(!away.contains { if case .notifyPaused = $0 { true } else { false } })
        }
        _ = machine.handle(.foregroundEntered)
        _ = machine.handle(.pause(a))
        #expect(machine.handle(.resume(a)) == [.write([a]), .removePausedNotification, .submitTask])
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
        // In the foreground the download goes on there; no new task is asked for until a tap
        // (decision 115).
        var foreground = running(task: .attached)
        #expect(foreground.handle(.taskExpired) == [.completeTask(success: false, title: nil), .clearStopFlag, .endUIKitTask])
        #expect(foreground.running == a)
        #expect(foreground.task == .none)
        #expect(foreground.handle(.foregroundEntered) == [])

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
            .write([a]), .completeTask(success: false, title: .pausedOpenNovelHere(.noInternet))))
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
            Candidate(configID: "multilingual", keyFingerprint: "k4", voiceName: "en-US-AndrewMultilingualNeural"),
            Candidate(configID: "off", keyFingerprint: "k5", voiceName: "zh-CN-YunyangNeural", isUsable: false),
            Candidate(configID: "yunxi", keyFingerprint: "k6", voiceName: "zh-CN-YunxiNeural"),
        ]
        let next = DownloadFailover.candidates(
            configs, jobSpeed: 1.25, failedKeys: ["k1"], tried: ["xiaoxiao"], bookLanguage: "zh-Hans")
        #expect(next.map(\.configID) == ["multilingual", "yunxi"])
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
        #expect(DownloadWait.quota.shortReason == .quotaUsedUp)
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
