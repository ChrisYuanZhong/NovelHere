import Foundation
import Listening
import ListeningCoordinator
import Synchronization
import Testing
@testable import SystemAdapters

/// The background driver's rules (design-3 §5.3), on `ContinuedProcessingCore` with a
/// scripted scheduler: the identifier, registering once, the handler's order, `register`
/// refusing, the 2 s watchdog, `cancelPending`, and the monotonic progress.
@Suite struct ContinuedProcessingIdentifierTests {
    /// `BGTaskScheduler` as a script.
    final class ScriptedScheduler: ContinuedTaskScheduling {
        struct State {
            var registered: [String] = []
            var submitted: [(identifier: String, title: String, subtitle: String)] = []
            var canceled: [String] = []
            var handlers: [String: @Sendable (any ContinuedTaskHandle) -> Void] = [:]
            var permits = true
            var failure: ContinuedSubmitError?
        }

        let state = Mutex(State())

        func register(identifier: String, launchHandler: @escaping @Sendable (any ContinuedTaskHandle) -> Void) -> Bool {
            state.withLock { state in
                state.registered.append(identifier)
                guard state.permits else { return false }
                state.handlers[identifier] = launchHandler
                return true
            }
        }

        func submit(identifier: String, title: String, subtitle: String) async throws(ContinuedSubmitError) {
            let failure = state.withLock { state -> ContinuedSubmitError? in
                state.submitted.append((identifier, title, subtitle))
                return state.failure
            }
            if let failure { throw failure }
        }

        func cancel(identifier: String) {
            state.withLock { $0.canceled.append(identifier) }
        }

        /// The system runs the launch handler of `identifier`.
        func launch(_ identifier: String, with task: any ContinuedTaskHandle) {
            let handler = state.withLock { $0.handlers[identifier] }
            handler?(task)
        }
    }

    /// A `BGContinuedProcessingTask` that records what was done to it, in order.
    final class RecordingTask: ContinuedTaskHandle {
        let calls = Mutex<[String]>([])
        let expiration = Mutex<(@Sendable () -> Void)?>(nil)

        func setExpirationHandler(_ handler: @escaping @Sendable () -> Void) {
            calls.withLock { $0.append("expirationHandler") }
            expiration.withLock { $0 = handler }
        }

        func setProgress(completed: Int64, total: Int64) {
            calls.withLock { $0.append("progress \(completed)/\(total)") }
        }

        func updateTitle(_ title: String, subtitle: String) {
            calls.withLock { $0.append("title \(title) · \(subtitle)") }
        }

        func setTaskCompleted(success: Bool) {
            calls.withLock { $0.append("completed \(success)") }
        }

        func expire() {
            expiration.withLock { $0 }?()
        }

        var all: [String] { calls.withLock { $0 } }
    }

    /// What the events and the background task saw, in one order.
    final class EventLog: Sendable {
        let entries = Mutex<[String]>([])
        let attached = Mutex<(any ContinuedTask)?>(nil)
        let delayed = Mutex<[(TimeInterval, @Sendable () -> Void)]>([])

        func append(_ entry: String) { entries.withLock { $0.append(entry) } }
        var all: [String] { entries.withLock { $0 } }

        var events: ContinuedTaskEvents {
            ContinuedTaskEvents(
                attached: { task in
                    self.append("attached")
                    self.attached.withLock { $0 = task }
                },
                raiseStopFlag: { self.append("stopFlag") },
                expired: { bridge in self.append("expired \(bridge?.rawValue ?? -1)") },
                progressNow: {
                    self.append("progressNow")
                    return (120, 1_000)
                })
        }

        /// Fires the delayed work (the watchdog) as if its time had come.
        func fireDelayed() {
            let work = delayed.withLock { state in
                defer { state = [] }
                return state
            }
            for (_, item) in work { item() }
        }
    }

    static func core(
        _ scheduler: ScriptedScheduler, log: EventLog, ids: [UUID] = [UUID(), UUID(), UUID()]
    ) -> ContinuedProcessingCore {
        let next = Mutex(ids)
        return ContinuedProcessingCore(
            bundleID: "com.chrisyuanzhong.HereBook", scheduler: scheduler,
            beginBackgroundTask: {
                log.append("uikitTask")
                return BackgroundTaskID(rawValue: 42)
            },
            after: { delay, work in log.delayed.withLock { $0.append((delay, work)) } },
            makeID: { next.withLock { $0.isEmpty ? UUID() : $0.removeFirst() } })
    }

    @Test func eachSubmissionGetsANewIdentifierUnderTheBundlesBufferPrefix() async {
        let scheduler = ScriptedScheduler()
        let first = UUID()
        let second = UUID()
        let core = Self.core(scheduler, log: EventLog(), ids: [first, second])
        let one = await core.request(title: "Downloading", subtitle: "1 h", events: EventLog().events)
        let two = await core.request(title: "Downloading", subtitle: "2 h", events: EventLog().events)
        #expect(one == .pending("com.chrisyuanzhong.HereBook.buffer.\(first.uuidString)"))
        #expect(two == .pending("com.chrisyuanzhong.HereBook.buffer.\(second.uuidString)"))
        // It matches Info.plist's `$(PRODUCT_BUNDLE_IDENTIFIER).buffer.*`.
        for result in [one, two] {
            guard case .pending(let identifier) = result else { continue }
            #expect(identifier.hasPrefix("com.chrisyuanzhong.HereBook.buffer."))
        }
        let state = scheduler.state.withLock { ($0.registered, $0.submitted.map(\.identifier), $0.submitted.map(\.subtitle)) }
        // Registered just before it is submitted, each identifier once.
        #expect(state.0 == state.1)
        #expect(Set(state.0).count == 2)
        #expect(state.2 == ["1 h", "2 h"])
    }

    @Test func anIdentifierIsNeverRegisteredTwice() async {
        let scheduler = ScriptedScheduler()
        let same = UUID()
        let core = Self.core(scheduler, log: EventLog(), ids: [same, same])
        #expect(await core.request(title: "t", subtitle: "s", events: EventLog().events) == .pending(
            "com.chrisyuanzhong.HereBook.buffer.\(same.uuidString)"))
        // The same identifier again (it can't happen with real UUIDs): refused, not registered.
        #expect(await core.request(title: "t", subtitle: "s", events: EventLog().events) == .failed("already registered"))
        #expect(scheduler.state.withLock { $0.registered.count } == 1)
    }

    @Test func aRefusedRegistrationSubmitsNothing() async {
        let scheduler = ScriptedScheduler()
        scheduler.state.withLock { $0.permits = false }
        let core = Self.core(scheduler, log: EventLog())
        #expect(await core.request(title: "t", subtitle: "s", events: EventLog().events) == .failed("not permitted"))
        #expect(scheduler.state.withLock { $0.submitted.isEmpty })
    }

    @Test func unavailableAndOtherSubmissionErrorsAreTold() async {
        let scheduler = ScriptedScheduler()
        let core = Self.core(scheduler, log: EventLog())
        scheduler.state.withLock { $0.failure = .unavailable }
        #expect(await core.request(title: "t", subtitle: "s", events: EventLog().events) == .unavailable)
        scheduler.state.withLock { $0.failure = .other("BGTaskSchedulerErrorDomain 2") }
        #expect(await core.request(title: "t", subtitle: "s", events: EventLog().events) == .failed("BGTaskSchedulerErrorDomain 2"))
    }

    @Test func theHandlerSetsTheExpirationHandlerThenTheProgressThenAttaches() async throws {
        let scheduler = ScriptedScheduler()
        let log = EventLog()
        let core = Self.core(scheduler, log: log)
        guard case .pending(let identifier) = await core.request(title: "t", subtitle: "s", events: log.events) else {
            Issue.record("submitted")
            return
        }
        let task = RecordingTask()
        scheduler.launch(identifier, with: task)
        #expect(task.all == ["expirationHandler", "progress 120/1000"])
        #expect(log.all == ["progressNow", "attached"])
        let attached = try #require(log.attached.withLock { $0 })
        attached.update(title: "Downloading “书”", subtitle: "3 h 10 min of 15 h")
        #expect(task.all.last == "title Downloading “书” · 3 h 10 min of 15 h")
    }

    @Test func theExpirationHandlerTakesAUIKitTaskRaisesTheFlagThenTellsTheRunner() async throws {
        let scheduler = ScriptedScheduler()
        let log = EventLog()
        let core = Self.core(scheduler, log: log)
        guard case .pending(let identifier) = await core.request(title: "t", subtitle: "s", events: log.events) else { return }
        let task = RecordingTask()
        scheduler.launch(identifier, with: task)
        task.expire()
        #expect(Array(log.all.suffix(3)) == ["uikitTask", "stopFlag", "expired 42"])
        // The watchdog is armed for 2 s.
        #expect(log.delayed.withLock { $0.map(\.0) } == [ContinuedProcessingCore.watchdogSeconds])
        #expect(ContinuedProcessingCore.watchdogSeconds == 2)
    }

    @Test func theWatchdogCompletesTheTaskUnsuccessfullyUnlessItWasFinished() async throws {
        let scheduler = ScriptedScheduler()
        let log = EventLog()
        let core = Self.core(scheduler, log: log)
        guard case .pending(let identifier) = await core.request(title: "t", subtitle: "s", events: log.events) else { return }
        let task = RecordingTask()
        scheduler.launch(identifier, with: task)
        task.expire()
        log.fireDelayed()
        #expect(task.all.filter { $0.hasPrefix("completed") } == ["completed false"])

        // Finished by the runner first: the watchdog does nothing, and finish is idempotent.
        let other = ScriptedScheduler()
        let otherLog = EventLog()
        let otherCore = Self.core(other, log: otherLog)
        guard case .pending(let second) = await otherCore.request(title: "t", subtitle: "s", events: otherLog.events) else { return }
        let finished = RecordingTask()
        other.launch(second, with: finished)
        finished.expire()
        let attached = try #require(otherLog.attached.withLock { $0 })
        attached.finish(success: false)
        attached.finish(success: true)
        otherLog.fireDelayed()
        #expect(finished.all.filter { $0.hasPrefix("completed") } == ["completed false"])
    }

    @Test func cancelPendingCancelsTheRequest() async {
        let scheduler = ScriptedScheduler()
        let core = Self.core(scheduler, log: EventLog())
        guard case .pending(let identifier) = await core.request(title: "t", subtitle: "s", events: EventLog().events) else { return }
        core.cancelPending(identifier)
        #expect(scheduler.state.withLock { $0.canceled } == [identifier])
    }

    @Test func progressNeverGoesBackAndNothingIsReportedAfterTheFinish() async throws {
        let scheduler = ScriptedScheduler()
        let log = EventLog()
        let core = Self.core(scheduler, log: log)
        guard case .pending(let identifier) = await core.request(title: "t", subtitle: "s", events: log.events) else { return }
        let task = RecordingTask()
        scheduler.launch(identifier, with: task)
        let attached = try #require(log.attached.withLock { $0 })
        attached.report(completed: 300, total: 1_000)
        attached.report(completed: 200, total: 1_100)
        attached.finish(success: true)
        attached.report(completed: 900, total: 1_000)
        attached.update(title: "late", subtitle: "late")
        #expect(task.all == [
            "expirationHandler", "progress 120/1000", "progress 300/1000", "progress 300/1100", "completed true",
        ])
    }
}
