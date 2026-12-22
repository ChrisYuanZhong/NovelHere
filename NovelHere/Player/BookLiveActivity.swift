import ActivityKit
import Foundation
import OSLog

/// The book's Live Activity (decision 151): one Play/Pause button on the Lock Screen and in
/// the Dynamic Island while Play with Other Apps is on, for the time another app has the
/// system's own controls.
///
/// iOS starts one only while the app is in the foreground (or for a tap on the activity or
/// the control), and another app takes the controls while NovelHere is in the background, so
/// it starts with a play and stays: playing, paused, and through the next book. It ends with
/// Stop, at the end of the book, and when the switch is turned off. The system ends it after
/// eight hours; the next play in the foreground starts another.
@MainActor
final class BookLiveActivity {
    typealias Shown = ListeningActivityAttributes.ContentState

    /// What a change of playback or of the switch does to the activity.
    enum Step: Equatable {
        case none
        case start(Shown)
        case update(Shown)
        case end
    }

    /// - Parameters:
    ///   - isOn: Play with Other Apps.
    ///   - listening: the open book as the activity shows it; nil when there is nothing to
    ///     play or pause (no book, stopped, ended).
    ///   - shown: what the activity shows; nil without one.
    ///   - canStart: iOS lets the app start one now.
    ///   - isDeclined: the listener swiped it away, or the system refused it, during this play.
    static func step(isOn: Bool, listening: Shown?, shown: Shown?, canStart: Bool, isDeclined: Bool) -> Step {
        guard isOn, let listening else { return shown == nil ? .none : .end }
        if let shown { return shown == listening ? .none : .update(listening) }
        // Never for a book that is only open: a play brings it.
        return listening.isPlaying && canStart && !isDeclined ? .start(listening) : .none
    }

    private static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "LiveActivity")

    private var activity: Activity<ListeningActivityAttributes>?
    private var shown: Shown?
    private var isDeclined = false
    private var wasPlaying = false
    private var hasLookedForLeftovers = false
    /// The updates, one after another.
    private var work: Task<Void, Never>?
    private var watch: Task<Void, Never>?

    func update(isOn: Bool, listening: Shown?, canStart: Bool) {
        adoptLeftover()
        let isPlaying = listening?.isPlaying == true
        if isPlaying && !wasPlaying { isDeclined = false }
        wasPlaying = isPlaying
        switch Self.step(isOn: isOn, listening: listening, shown: shown, canStart: canStart, isDeclined: isDeclined) {
        case .none:
            break
        case .start(let state):
            start(state)
        case .update(let state):
            guard let id = activity?.id else { return }
            shown = state
            enqueue { await Self.update(id, to: state) }
        case .end:
            guard let id = activity?.id else { return }
            forget()
            enqueue { await Self.end(id) }
        }
    }

    private func start(_ state: Shown) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            let started = try Activity.request(
                attributes: ListeningActivityAttributes(), content: ActivityContent(state: state, staleDate: nil))
            follow(started, showing: state)
        } catch {
            isDeclined = true
            Self.logger.info("Live Activity not started: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// One that outlived the app (suspended while paused, then ended by the system) goes on
    /// showing this app's book; more than one never belongs there.
    private func adoptLeftover() {
        guard !hasLookedForLeftovers else { return }
        hasLookedForLeftovers = true
        for leftover in Activity<ListeningActivityAttributes>.activities {
            if activity == nil, leftover.activityState == .active {
                follow(leftover, showing: leftover.content.state)
            } else {
                let id = leftover.id
                enqueue { await Self.end(id) }
            }
        }
    }

    private func follow(_ followed: Activity<ListeningActivityAttributes>, showing state: Shown) {
        activity = followed
        shown = state
        let id = followed.id
        let states = followed.activityStateUpdates
        watch = Task { [weak self] in
            for await state in states {
                switch state {
                case .dismissed, .ended:
                    guard let self, self.activity?.id == id else { return }
                    // Swiped away: not again before the next play. Ended by the system after
                    // its eight hours: gone from the Lock Screen too, and started again.
                    self.isDeclined = state == .dismissed
                    self.forget()
                    if state == .ended { self.enqueue { await Self.end(id) } }
                    return
                default:
                    break
                }
            }
        }
    }

    private func forget() {
        activity = nil
        shown = nil
        watch?.cancel()
        watch = nil
    }

    private func enqueue(_ step: @escaping @Sendable () async -> Void) {
        let previous = work
        work = Task {
            await previous?.value
            await step()
        }
    }

    /// By id: an `Activity` is not `Sendable`.
    private nonisolated static func update(_ id: String, to state: Shown) async {
        for activity in Activity<ListeningActivityAttributes>.activities where activity.id == id {
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
    }

    private nonisolated static func end(_ id: String) async {
        for activity in Activity<ListeningActivityAttributes>.activities where activity.id == id {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// The app is being closed by the listener: the activity goes with it, as the system's
    /// own player does. Waits for it, briefly: nothing runs after the caller returns.
    nonisolated static func endAllNow() {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            for activity in Activity<ListeningActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 1)
    }
}
