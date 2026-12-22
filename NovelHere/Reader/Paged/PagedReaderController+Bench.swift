#if DEBUG
    import CoreFoundation
    import OSLog
    import QuartzCore
    import ReaderLayout
    import UIKit

    /// The paged scrub bench (`-NHPagedBenchScrub 1`, Debug builds only; requests-5 decision
    /// 45), once per process, two seconds after the paged reader first comes to rest. It drives
    /// the reader's model as the bottom bar does (`beginScrub(atX:bar:)`, one `scrubMoved(toX:)`
    /// per display frame, `endScrub()`), in the page turn the reader has, after twelve plain
    /// turns forward from the middle chapter's start, one every 0.6 s, as a reader taps
    /// through pages (each one's longest main-thread stretch is logged). The scrub's two cases:
    /// 1. Fast: from the capsule's place to the bar's trailing end in 0.4 s, to its leading end
    ///    in 0.4 s, to 70% of the bar in 0.15 s, then still until the text reaches the
    ///    slider's page, 0.3 s more, and the lift.
    /// 2. Slow: 40 points a second toward the bar's leading end for 2 s, then the same stop
    ///    and lift.
    ///
    /// It logs, under the category PagedBench, per case: the page steps reached, the turns
    /// started animated and at once (and the main-thread time of each start: making the page
    /// and starting its transition), the turns' durations, the display frames and those
    /// dropped (an interval over 1.5 frames counts the frames it spans), the main thread's busy
    /// time (each run-loop pass from waking to sleeping), and the wait from the finger's stop
    /// to the slider's page on screen against one turn's duration.
    @MainActor
    final class PagedScrubBench {
        static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "PagedBench")
        fileprivate static var hasRun = false

        private enum Step {
            /// Plain turns forward: how many were asked for.
            case turns(start: CFTimeInterval, asked: Int)
            case fast(start: CFTimeInterval)
            case slow(start: CFTimeInterval)
            /// The finger is still since `stop`; `reachedAt` once the slider's page is shown.
            case holding(next: Bool, stop: CFTimeInterval, reachedAt: CFTimeInterval?)
            case done
        }

        private weak var controller: PagedReaderController?
        private var link: CADisplayLink?
        private var observer: CFRunLoopObserver?
        private var step = Step.done
        private var caseName = ""
        private var bar = ScrubBar(minX: 0, maxX: 0, track: 1)
        private var startX: CGFloat = 0
        private var fingerX: CGFloat = 0

        // One case's measures.
        private var caseStart: CFTimeInterval = 0
        private var lastFrame: CFTimeInterval?
        private var frames = 0
        private var dropped = 0
        private var longestFrame: Double = 0
        private var passStart: CFTimeInterval?
        private var busy: Double = 0
        private var longestPass: Double = 0
        /// Each plain turn's longest main-thread pass.
        private var turnPasses: [Double] = []
        private var steps = 0
        private var animatedStarts: [Double] = []
        private var atOnceStarts: [Double] = []
        private var turnBegan: CFTimeInterval?
        private var turnDurations: [Double] = []

        init(controller: PagedReaderController) {
            self.controller = controller
        }

        func start() {
            guard let controller, let window = controller.view.window else { return }
            let width = window.bounds.width
            let inset = ReaderBottomBar.sideMargin + ReaderBottomBar.lineInset
            bar = ScrubBar(minX: 0, maxX: width, track: max(width - 2 * inset, 1))
            startX = width / 2
            Self.logger.info("Paged bench start: \(String(describing: controller.turn), privacy: .public), width \(Int(width))")
            observeRunLoop()
            self.link = FrameRate.displayLink(target: self, selector: #selector(tick), in: nil)
            // Always the same pages, whatever place the last run left; a moment to come to rest.
            controller.go(
                to: .containing(chapter: controller.reader.chapterCount / 2, offset: 0), direction: .forward, animated: false,
                keepsAnchor: false)
            step = .turns(start: CACurrentMediaTime() + 1, asked: 0)
        }

        // MARK: - Hooks from the controller

        func scrubTurnStarted(animated: Bool, milliseconds: Double) {
            if animated {
                animatedStarts.append(milliseconds)
                turnBegan = CACurrentMediaTime()
            } else {
                atOnceStarts.append(milliseconds)
            }
        }

        /// A scrub's animated turn completed (the run-loop turn after its completion).
        func scrubTurnFinished() {
            guard let began = turnBegan else { return }
            turnDurations.append((CACurrentMediaTime() - began) * 1000)
            turnBegan = nil
        }

        // MARK: - The script

        private func begin(fast: Bool, at time: CFTimeInterval) {
            guard let controller else { return }
            caseName = fast ? "fast" : "slow"
            caseStart = time
            lastFrame = nil
            frames = 0
            dropped = 0
            longestFrame = 0
            busy = 0
            longestPass = 0
            steps = 0
            animatedStarts = []
            atOnceStarts = []
            turnBegan = nil
            turnDurations = []
            fingerX = startX
            guard controller.reader.beginScrub(atX: fingerX, bar: bar) else {
                Self.logger.info("Paged bench \(self.caseName, privacy: .public): the scrub did not open")
                finish()
                return
            }
            step = fast ? .fast(start: time) : .slow(start: time)
        }

        @objc private func tick(_ link: CADisplayLink) {
            guard let controller else {
                finish()
                return
            }
            let now = link.timestamp
            measureFrame(link)
            switch step {
            case .turns(let start, let asked):
                guard now - start >= 0.6 * Double(asked) else { return }
                if asked > 0 { turnPasses.append(longestPass) }
                longestPass = 0
                guard asked < 12 else {
                    reportTurns(controller)
                    step = .done
                    // The text settles and saves before the scrub begins.
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(1))
                        self?.begin(fast: true, at: CACurrentMediaTime())
                    }
                    return
                }
                _ = controller.turnPage(forward: true)
                step = .turns(start: start, asked: asked + 1)
            case .fast(let start):
                let t = now - start
                let right = bar.maxX - 8
                let left = bar.minX + 8
                let x: CGFloat =
                    switch t {
                    case ..<0.4: startX + (right - startX) * CGFloat(t / 0.4)
                    case ..<0.8: right + (left - right) * CGFloat((t - 0.4) / 0.4)
                    case ..<0.95: left + (bar.minX + 0.7 * (bar.maxX - bar.minX) - left) * CGFloat((t - 0.8) / 0.15)
                    default: bar.minX + 0.7 * (bar.maxX - bar.minX)
                    }
                move(to: x, controller)
                if t >= 0.95 { step = .holding(next: true, stop: controller.reader.scrubFingerMoved, reachedAt: nil) }
            case .slow(let start):
                let t = now - start
                move(to: max(startX - CGFloat(40 * t), bar.minX + 8), controller)
                if t >= 2 { step = .holding(next: false, stop: controller.reader.scrubFingerMoved, reachedAt: nil) }
            case .holding(let next, let stop, let reachedAt):
                if let reachedAt {
                    guard now - reachedAt >= 0.3 else { return }
                    controller.reader.endScrub()
                    report(controller, wait: reachedAt - stop)
                    if next {
                        step = .done
                        // The text settles and saves before the slow case begins.
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .seconds(1))
                            self?.begin(fast: false, at: CACurrentMediaTime())
                        }
                    } else {
                        finish()
                    }
                } else if isAtSlidersPage(controller) {
                    step = .holding(next: next, stop: stop, reachedAt: CACurrentMediaTime())
                } else if now - stop > 3 {
                    Self.logger.info("Paged bench \(self.caseName, privacy: .public): the slider's page was not reached in 3 s")
                    controller.reader.endScrub()
                    finish()
                }
            case .done:
                break
            }
        }

        private func move(to x: CGFloat, _ controller: PagedReaderController) {
            guard x != fingerX else { return }
            fingerX = x
            let before = controller.reader.scrubSession?.tracker?.page
            controller.reader.scrubMoved(toX: x)
            if controller.reader.scrubSession?.tracker?.page != before { steps += 1 }
        }

        /// No turn in flight, nothing waiting, and the page shown is the slider's.
        private func isAtSlidersPage(_ controller: PagedReaderController) -> Bool {
            guard !controller.isAnimatingTurn, controller.pendingScrubPage == nil,
                let slider = controller.reader.scrubSession?.tracker?.page, let shown = controller.current?.shown,
                let pagination = shown.chapter.pagination
            else { return false }
            return pagination.index(of: shown.page.range) == slider
        }

        // MARK: - Measures

        private func measureFrame(_ link: CADisplayLink) {
            defer { lastFrame = link.timestamp }
            guard let lastFrame else { return }
            frames += 1
            let interval = link.timestamp - lastFrame
            let nominal = max(link.targetTimestamp - link.timestamp, 1.0 / 120)
            longestFrame = max(longestFrame, interval * 1000)
            if interval > 1.5 * nominal { dropped += Int((interval / nominal).rounded()) - 1 }
        }

        /// The main thread's busy time: each run-loop pass from waking to going to sleep.
        private func observeRunLoop() {
            let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
            let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { [weak self] _, activity in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let now = CACurrentMediaTime()
                    if activity == .afterWaiting {
                        self.passStart = now
                    } else if let start = self.passStart {
                        let milliseconds = (now - start) * 1000
                        self.busy += milliseconds
                        self.longestPass = max(self.longestPass, milliseconds)
                        self.passStart = nil
                    }
                }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            self.observer = observer
        }

        private func reportTurns(_ controller: PagedReaderController) {
            let passes = turnPasses.map { $0.formatted(.number.precision(.fractionLength(1))) }.joined(separator: " ")
            let mean = turnPasses.reduce(0, +) / Double(max(turnPasses.count, 1))
            Self.logger.info(
                """
                Paged bench turns (\(String(describing: controller.turn), privacy: .public)): longest main-thread pass of each: \
                \(passes, privacy: .public) ms, mean \(mean, format: .fixed(precision: 1)) ms; frames \(self.frames), \
                dropped \(self.dropped), longest \(self.longestFrame, format: .fixed(precision: 1)) ms; \
                main thread busy \(self.busy, format: .fixed(precision: 0)) ms
                """)
        }

        private func report(_ controller: PagedReaderController, wait: Double) {
            let elapsed = (CACurrentMediaTime() - caseStart) * 1000
            let turn = turnDurations.max() ?? 0
            let mean = turnDurations.isEmpty ? 0 : turnDurations.reduce(0, +) / Double(turnDurations.count)
            let starts = animatedStarts + atOnceStarts
            let startMean = starts.isEmpty ? 0 : starts.reduce(0, +) / Double(starts.count)
            Self.logger.info(
                """
                Paged bench \(self.caseName, privacy: .public) (\(String(describing: controller.turn), privacy: .public)): \
                page steps \(self.steps), turns animated \(self.animatedStarts.count), at once \(self.atOnceStarts.count); \
                turn start on the main thread mean \(startMean, format: .fixed(precision: 2)) ms, max \(starts.max() ?? 0, format: .fixed(precision: 2)) ms; \
                turn duration mean \(mean, format: .fixed(precision: 0)) ms, max \(turn, format: .fixed(precision: 0)) ms; \
                frames \(self.frames), dropped \(self.dropped), longest \(self.longestFrame, format: .fixed(precision: 1)) ms; \
                main thread busy \(self.busy, format: .fixed(precision: 0)) ms of \(elapsed, format: .fixed(precision: 0)) ms, \
                longest pass \(self.longestPass, format: .fixed(precision: 1)) ms; \
                wait from the finger's stop to the slider's page \(wait * 1000, format: .fixed(precision: 0)) ms \
                (one turn \(turn, format: .fixed(precision: 0)) ms)
                """)
        }

        private func finish() {
            step = .done
            link?.invalidate()
            link = nil
            if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
            observer = nil
            controller?.pagedBench = nil
            Self.logger.info("Paged bench done")
        }
    }

    extension PagedReaderController {
        /// Starts the paged scrub bench once per process when asked, two seconds after the
        /// first rest.
        func startPagedBenchIfAsked() {
            guard !PagedScrubBench.hasRun, isAttached, UserDefaults.standard.bool(forKey: "NHPagedBenchScrub") else { return }
            PagedScrubBench.hasRun = true
            let bench = PagedScrubBench(controller: self)
            pagedBench = bench
            Task {
                try? await Task.sleep(for: .seconds(2))
                bench.start()
            }
        }
    }
#endif
