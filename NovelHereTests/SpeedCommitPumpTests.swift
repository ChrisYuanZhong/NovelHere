import Testing
@testable import NovelHere

/// The shared `CommitPump` (design-2 §1.10): one commit per intent for the speed, and the
/// same for the pitch and style-strength sliders of Advanced (§7.6, §8.1). A manual clock
/// stands in for the timers.
@MainActor
struct SpeedCommitPumpTests {
    /// Timers that fire only when the test moves the clock.
    @MainActor
    final class ManualTimers {
        final class Timer: CommitTimer {
            let due: Duration
            let fire: @MainActor () -> Void
            var isCanceled = false

            init(due: Duration, fire: @escaping @MainActor () -> Void) {
                self.due = due
                self.fire = fire
            }

            func cancel() {
                isCanceled = true
            }
        }

        private(set) var now: Duration = .zero
        private var timers: [Timer] = []

        func start(after delay: Duration, fire: @escaping @MainActor () -> Void) -> any CommitTimer {
            let timer = Timer(due: now + delay, fire: fire)
            timers.append(timer)
            return timer
        }

        /// Moves the clock, firing each timer that comes due, in order.
        func advance(by duration: Duration) {
            let end = now + duration
            while let next = timers.filter({ !$0.isCanceled && $0.due <= end }).min(by: { $0.due < $1.due }) {
                now = next.due
                next.isCanceled = true
                next.fire()
            }
            now = end
        }
    }

    /// A pump, its clock and what it committed.
    final class Rig<Value: Equatable> {
        let timers: ManualTimers
        var commits: [Value] = []
        var pump: CommitPump<Value>!

        @MainActor
        init(committed: Value, releaseSettle: Duration? = nil, label: String = "test") {
            let timers = ManualTimers()
            self.timers = timers
            pump = CommitPump(
                committed: committed, releaseSettle: releaseSettle, label: label,
                startTimer: { delay, fire in timers.start(after: delay, fire: fire) }
            ) { [unowned self] value in
                commits.append(value)
            }
        }
    }

    // MARK: Speed

    /// Three VoiceOver steps: one commit, exactly 0.8 s after the last.
    @Test func threeStepsMakeOneCommitAfterTheLast() {
        let rig = Rig(committed: 1.0)
        rig.pump.change(1.05)
        rig.timers.advance(by: .milliseconds(300))
        rig.pump.change(1.1)
        rig.timers.advance(by: .milliseconds(300))
        rig.pump.change(1.15)
        rig.timers.advance(by: .milliseconds(799))
        #expect(rig.commits.isEmpty)
        #expect(rig.pump.shown == 1.15)
        rig.timers.advance(by: .milliseconds(1))
        #expect(rig.commits == [1.15])
        rig.timers.advance(by: .seconds(5))
        #expect(rig.commits == [1.15])
    }

    @Test func aDragCommitsOnlyOnRelease() {
        let rig = Rig(committed: 1.0)
        rig.pump.beginEditing()
        for value in [1.05, 1.2, 1.35, 1.5] {
            rig.pump.change(value)
            rig.timers.advance(by: .seconds(1))
        }
        #expect(rig.commits.isEmpty)
        #expect(rig.pump.shown == 1.5)
        rig.pump.endEditing(1.5)
        #expect(rig.commits == [1.5])
        rig.timers.advance(by: .seconds(5))
        #expect(rig.commits == [1.5])
    }

    /// VoiceOver's adjustable action and keyboard arrows come without a drag: one commit
    /// 0.8 s after the last.
    @Test func changesWithoutADragCommitOnceAfterTheLast() {
        let rig = Rig(committed: 1.0)
        rig.pump.change(0.95)
        rig.timers.advance(by: .milliseconds(500))
        rig.pump.change(0.9)
        rig.timers.advance(by: .milliseconds(500))
        rig.pump.change(0.85)
        rig.timers.advance(by: .milliseconds(800))
        #expect(rig.commits == [0.85])
    }

    @Test func anEqualValueIsNotCommitted() {
        let rig = Rig(committed: 1.25)
        rig.pump.change(1.3)
        rig.pump.change(1.25)
        rig.timers.advance(by: .seconds(1))
        #expect(rig.commits.isEmpty)
        rig.pump.beginEditing()
        rig.pump.endEditing(1.25)
        #expect(rig.commits.isEmpty)
        rig.pump.commitNow(1.25)
        #expect(rig.commits.isEmpty)
    }

    @Test func flushCommitsAPendingValueAtOnce() {
        let rig = Rig(committed: 1.0)
        rig.pump.change(1.4)
        rig.pump.flush()
        #expect(rig.commits == [1.4])
        rig.timers.advance(by: .seconds(1))
        #expect(rig.commits == [1.4])
        rig.pump.flush()
        #expect(rig.commits == [1.4])
    }

    /// The popover closing mid-drag still commits what is shown.
    @Test func flushDuringADragCommits() {
        let rig = Rig(committed: 1.0)
        rig.pump.beginEditing()
        rig.pump.change(1.6)
        rig.pump.flush()
        #expect(rig.commits == [1.6])
        #expect(!rig.pump.isEditing)
    }

    @Test func normalSpeedCommitsAtOnceAndCancelsTheWait() {
        let rig = Rig(committed: 1.5)
        rig.pump.change(1.55)
        rig.pump.commitNow(1)
        #expect(rig.commits == [1])
        rig.timers.advance(by: .seconds(1))
        #expect(rig.commits == [1])
    }

    /// The momentum rule (C1): with a settle time, values that keep coming after the
    /// release make one commit once the value is still.
    @Test func aSettlingReleaseCommitsOnceWhenStill() {
        let rig = Rig(committed: 1.0, releaseSettle: .milliseconds(250))
        rig.pump.beginEditing()
        rig.pump.change(1.4)
        rig.pump.endEditing(1.4)
        rig.timers.advance(by: .milliseconds(100))
        rig.pump.change(1.45)
        rig.timers.advance(by: .milliseconds(100))
        rig.pump.change(1.5)
        rig.timers.advance(by: .milliseconds(249))
        #expect(rig.commits.isEmpty)
        rig.timers.advance(by: .milliseconds(1))
        #expect(rig.commits == [1.5])
    }

    /// Siri or the lock screen changed the speed: shown unless the user has a change pending.
    @Test func anOutsideValueIsAdoptedOnlyWhenNothingIsPending() {
        let rig = Rig(committed: 1.0)
        rig.pump.adopt(1.35)
        #expect(rig.pump.shown == 1.35)
        rig.pump.change(1.4)
        rig.pump.adopt(2)
        #expect(rig.pump.shown == 1.4)
        rig.timers.advance(by: .seconds(1))
        #expect(rig.commits == [1.4])
        rig.pump.beginEditing()
        rig.pump.adopt(0.5)
        #expect(rig.pump.shown == 1.4)
    }

    // MARK: The editor's sliders

    /// Pitch: steps of 5 through VoiceOver make one commit, Default commits at once.
    @Test func pitchCommitsOncePerIntent() {
        let rig = Rig(committed: 0, label: "pitch")
        rig.pump.change(5)
        rig.pump.change(10)
        rig.pump.change(15)
        rig.timers.advance(by: .milliseconds(800))
        #expect(rig.commits == [15])
        rig.pump.beginEditing()
        rig.pump.change(-20)
        rig.pump.endEditing(-20)
        #expect(rig.commits == [15, -20])
        rig.pump.commitNow(0)
        #expect(rig.commits == [15, -20, 0])
    }

    @Test func styleStrengthCommitsOnReleaseAndFlush() {
        let rig = Rig(committed: 1.0, label: "style strength")
        rig.pump.beginEditing()
        rig.pump.change(1.3)
        rig.pump.change(1.7)
        #expect(rig.commits.isEmpty)
        rig.pump.endEditing(1.7)
        rig.pump.change(1.8)
        rig.pump.flush()
        #expect(rig.commits == [1.7, 1.8])
    }

    /// The sliders' grid: pitch in steps of 5 from −50, strength in tenths from 0.1.
    @Test func slidersSnapToTheirGrid() {
        #expect(PumpedSlider.snapped(12, step: 5, in: -50...50) == 10)
        #expect(PumpedSlider.snapped(13, step: 5, in: -50...50) == 15)
        #expect(PumpedSlider.snapped(-60, step: 5, in: -50...50) == -50)
        #expect(PumpedSlider.snapped(1.04, step: 0.1, in: 0.1...2) == 1)
        #expect(PumpedSlider.snapped(1.26, step: 0.1, in: 0.1...2) == 1.3)
        #expect(PumpedSlider.snapped(2.5, step: 0.1, in: 0.1...2) == 2)
    }

    // MARK: The speed editor

    @Test func aDragIntoOneCountsOneDetentEntry() {
        let timers = ManualTimers()
        var commits: [Double] = []
        let editor = PlayerSpeedEditor(rate: 1.2, startTimer: { timers.start(after: $0, fire: $1) }) { commits.append($0) }
        editor.beginDrag()
        editor.drag(1.1, in: 0.5...2)
        editor.drag(1.01, in: 0.5...2)
        editor.drag(1.06, in: 0.5...2)
        #expect(editor.pump.shown == 1)
        editor.drag(0.9, in: 0.5...2)
        editor.drag(1.0, in: 0.5...2)
        #expect(editor.detentEntries == 2)
        editor.endDrag()
        #expect(commits == [1])
        // VoiceOver's steps are not drags: no detent entries, one commit after the last.
        editor.step(up: true, in: 0.5...2)
        editor.step(up: true, in: 0.5...2)
        editor.step(up: true, in: 0.5...2)
        #expect(editor.detentEntries == 2)
        timers.advance(by: .milliseconds(800))
        #expect(commits == [1, 1.15])
    }
}
