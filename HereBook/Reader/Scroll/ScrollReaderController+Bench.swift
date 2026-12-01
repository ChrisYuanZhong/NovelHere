#if DEBUG
    import CoreModel
    import Darwin
    import OSLog
    import QuartzCore
    import ReaderLayout
    import UIKit

    /// A scripted scroll that measures the scrolling reader (`-HBScrollBench 1`, Debug builds
    /// only; design §9), once per process, two seconds after the first rest:
    /// 1. Down: a display link moves the offset 150 points a frame, timing each frame's
    ///    layout and commit (`layoutIfNeeded` and `CATransaction.flush`), until three chapter
    ///    boundaries are crossed (Scroll (Infinite)) or the chapter's end (Scroll), at most
    ///    2,000 frames. An edge not ready yet holds the scroll until its chapter joins.
    /// 2. Up, the same, back past where it started to three boundaries above it (Scroll
    ///    (Infinite); the chapter's start in Scroll), so chapters join above during the
    ///    scroll and shift it.
    /// 3. Three jumps (a chapter's start, the middle of the largest chapter attached, a far
    ///    chapter), each timed to its first slice drawn.
    /// 4. With `-HBScrollBenchScrub 1` (read here; design.md §10), the bottom bar's scrub,
    ///    driving the surface directly (`beginScrub`, `scrub(to:)`, `endScrub`) at 120
    ///    events a second: the place's chapter (or, when that is under four screens, the
    ///    largest chapter attached, shown first) from 0 to 1 over 1 s, back to 0.3 over 0.5 s,
    ///    then to 1 within 0.1 s (the fast case), then a slow drag back for 1 s (the slow
    ///    case), then the lift once the text is there. As a finger's touches do, the events
    ///    due come once per display frame, only the latest passed on, and only when the
    ///    finger's place changed: in the slow case it moves by one pixel of the track
    ///    (`slowQuantum`) every few frames. Each frame the scrub moves the text is timed as
    ///    the scroll's are; a fast-case frame that leaves the text short of the slider's place
    ///    counts as behind (requests-4 decision 31: there should be none); in the slow case
    ///    the text's move each frame is logged (decision 44: it moves every frame, by a
    ///    share of a sample's step, not by whole steps with still frames between).
    ///
    /// It logs, under the category ScrollBench, the frames' p50, p95 and max, the frames over
    /// 8.3 and 16.7 ms, the most slices made in one frame, the shifts and the largest drift of
    /// a probe line across them (0 when the text holds still), the most blocks attached, the
    /// live slices and their backing, and `phys_footprint`. For the scroll and scrub phases
    /// also the blank-slice frames (a slice view meeting the screen with its content set but
    /// no image yet) and the slices drawn on the main actor per frame; for the scrub, the
    /// renders started and skipped as canceled, and its p95 against the scroll phases'. The
    /// stepped scroll never decelerates; a real fling is tried by hand.
    final class ScrollBench {
        static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "ScrollBench")
        fileprivate static var hasRun = false
        static let step: CGFloat = 150
        static let maximumFrames = 2_000
        /// Frames an edge not ready may hold the scroll before the phase ends.
        static let maximumWait = 240
        /// Frames a jump may take before it counts as not drawn.
        static let maximumJumpFrames = 300

        private enum Phase: String {
            case down, up, jumps, scrub, done
        }

        /// The scrub phase's steps.
        private enum ScrubStep {
            /// The chapter to scrub is picked (and shown, when it is not the place's).
            case choosing
            /// Waiting for that chapter at rest, for so many frames.
            case showing(chapter: Int, frames: Int)
            /// The scripted scrub, from its first event's time; `events` fed so far.
            case scripted(chapter: Int, start: CFTimeInterval, events: Int)
            /// The script is over; the text catches up with the last place, for so many frames.
            case catchingUp(frames: Int)
        }

        /// Where a frame the scrub applies begins: what the bench reads before the offset
        /// moves (`ScrollReaderController.applyScrub`).
        struct FrameStart {
            let time: CFTimeInterval
            let offset: CGFloat
            let shifted: CGFloat
            let made: Int
            let drawnNow: Int

            init(_ controller: ScrollReaderController) {
                offset = controller.scrollView.contentOffset.y
                shifted = controller.shiftTotal
                made = controller.scrollView.slicesMade
                drawnNow = ScrollSliceView.rendersNow
                time = CACurrentMediaTime()
            }
        }

        /// The scrub phase runs (`-HBScrollBenchScrub 1`).
        static var runsScrub: Bool { UserDefaults.standard.bool(forKey: "HBScrollBenchScrub") }
        /// The scrub's events a second.
        static let scrubEventRate: Double = 120
        /// A chapter under this many screens is too short to measure a scrub in.
        static let shortestScrub: CGFloat = 4

        private weak var controller: ScrollReaderController?
        private var link: CADisplayLink?
        private var phase = Phase.down
        /// The scripted scroll is under way: the reader is not at rest.
        private(set) var isMoving = false
        private var startPlace = TextPosition(chapterIndex: 0)
        private var frames: [Double] = []
        /// Each frame's parts: setting the offset (the window), layout (tiling, slices made)
        /// and the commit (drawing), in ms, with the slices made.
        private var parts: [(offset: Double, layout: Double, commit: Double, made: Int)] = []
        private var waits = 0
        private var mostSlices = 0
        private var shiftsAtStart = 0
        private var maximumDrift: CGFloat = 0
        private var mostBlocks = 0
        /// A line followed across shifts: its chapter, column y and last screen y.
        private var probe: (chapter: Int, columnY: CGFloat, screenY: CGFloat)?
        private var footprintStart: UInt64 = 0
        private var footprintPeak: UInt64 = 0
        private var jumps: [TextPosition] = []
        private var jumpStart: CFTimeInterval?
        private var jumpFrames = 0
        private var jumpTimes: [Double] = []
        private var jumpDrawn: CFTimeInterval?
        private var jumpTarget: TextPosition?
        /// The scroll phases' p95, which the scrub's is held against.
        private var scrollP95: [Phase: Double] = [:]
        private var scrubState = ScrubStep.choosing
        /// The scrub's frames are timed here.
        private(set) var measuresScrubFrames = false
        /// Scrub frames that ended with the text short of the slider's place.
        private var behindFrames = 0
        /// The slow case: the place last passed on, the samples passed on, and the text's
        /// place each frame (shifts taken out).
        private var lastFed: Double?
        private var slowSamples = 0
        private var slowPlaces: [CGFloat] = []
        /// Records the text's place at the end of the run-loop pass of a slow-case frame, after
        /// every display link of that frame and Core Animation's commit: what the frame shows.
        private var slowObserver: CFRunLoopObserver?
        private var recordsSlowPlace = false
        /// Frames with a slice view meeting the screen whose content has no image yet.
        private var blankFrames = 0
        /// Slices drawn on the main actor in each frame timed.
        private var drawnNow: [Int] = []
        private var rendersAtStart = (started: 0, skipped: 0)
        private var scrubChapter: Int?

        init(controller: ScrollReaderController) {
            self.controller = controller
        }

        func start() {
            guard let controller, let place = controller.livePlace else { return }
            startPlace = place
            footprintStart = Self.footprint()
            footprintPeak = footprintStart
            Self.logger.info(
                "Bench start: \(controller.isContinuous ? "infiniteScroll" : "scroll", privacy: .public), chapter \(place.chapterIndex), footprint \(Self.megabytes(self.footprintStart)) MB"
            )
            beginPhase(.down, controller)
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func tick(_ link: CADisplayLink) {
            guard let controller else {
                link.invalidate()
                return
            }
            switch phase {
            case .down, .up: scroll(controller)
            case .jumps: jump(controller)
            case .scrub: scrub(controller, at: link.targetTimestamp)
            case .done: link.invalidate()
            }
        }

        // MARK: - Scrolling

        private func beginPhase(_ phase: Phase, _ controller: ScrollReaderController) {
            self.phase = phase
            frames = []
            parts = []
            waits = 0
            blankFrames = 0
            drawnNow = []
            mostSlices = 0
            maximumDrift = 0
            mostBlocks = controller.strip.blocks.count
            shiftsAtStart = controller.shiftCount
            isMoving = phase == .down || phase == .up
            pickProbe(controller)
        }

        private func scroll(_ controller: ScrollReaderController) {
            let scrollView = controller.scrollView
            let maximum = max(controller.strip.height - scrollView.bounds.height, 0)
            let old = scrollView.contentOffset.y
            let requested = min(max(old + (phase == .down ? Self.step : -Self.step), 0), maximum)
            guard abs(requested - old) >= 0.5 else {
                // An edge: a chapter is on its way, or this is the end of the run.
                waits += 1
                if isFinished(controller) || waits > Self.maximumWait { endPhase(controller) }
                return
            }
            waits = 0
            let start = FrameStart(controller)
            scrollView.contentOffset.y = requested
            measure(start, controller)
            if isFinished(controller) || frames.count >= Self.maximumFrames { endPhase(controller) }
        }

        /// A frame whose offset was just set: its layout and commit are timed, with what it
        /// made and drew, whether a slice on screen was left without its image, and the
        /// probe line's drift.
        private func measure(_ start: FrameStart, _ controller: ScrollReaderController) {
            let scrollView = controller.scrollView
            let offsetSet = CACurrentMediaTime()
            scrollView.layoutIfNeeded()
            let laidOut = CACurrentMediaTime()
            CATransaction.flush()
            let end = CACurrentMediaTime()
            let made = scrollView.slicesMade - start.made
            frames.append((end - start.time) * 1000)
            parts.append(((offsetSet - start.time) * 1000, (laidOut - offsetSet) * 1000, (end - laidOut) * 1000, made))
            mostSlices = max(mostSlices, made)
            drawnNow.append(ScrollSliceView.rendersNow - start.drawnNow)
            if hasBlankSlice(controller) { blankFrames += 1 }
            mostBlocks = max(mostBlocks, controller.strip.blocks.count)
            // What the scroll itself moved: the offset's change (UIScrollView keeps it on the
            // pixel grid) less the shifts that came with it.
            checkProbe(controller, moved: scrollView.contentOffset.y - start.offset - (controller.shiftTotal - start.shifted))
            if frames.count % 30 == 0 { footprintPeak = max(footprintPeak, Self.footprint()) }
        }

        /// A slice view meeting the screen shows nothing although its slice is set: its
        /// render has not come back.
        private func hasBlankSlice(_ controller: ScrollReaderController) -> Bool {
            let bounds = controller.scrollView.bounds
            return controller.scrollView.live.values.contains { view in
                view.content != nil && view.layer.contents == nil && view.frame.intersects(bounds)
            }
        }

        private func isFinished(_ controller: ScrollReaderController) -> Bool {
            guard let place = controller.livePlace else { return true }
            let scrollView = controller.scrollView
            let atEnd = scrollView.contentOffset.y >= controller.strip.height - scrollView.bounds.height - 0.5
            switch phase {
            case .down:
                let last = controller.strip.blocks.last
                let bookEnds = last?.extent.tail != nil && (last?.chapter ?? 0) + 1 >= controller.reader.chapterCount
                if controller.isContinuous { return place.chapterIndex >= startPlace.chapterIndex + 3 || (atEnd && bookEnds) }
                return atEnd && last?.extent.tail != nil
            case .up:
                let first = controller.strip.blocks.first
                let atTop = scrollView.contentOffset.y <= 0.5 && first?.extent.lead != nil
                if controller.isContinuous { return place.chapterIndex <= startPlace.chapterIndex - 3 || (atTop && first?.chapter == 0) }
                return atTop
            case .jumps, .scrub, .done:
                return true
            }
        }

        private func pickProbe(_ controller: ScrollReaderController) {
            guard let place = controller.livePlace, let block = controller.strip.block(chapter: place.chapterIndex),
                let column = controller.blockColumns[place.chapterIndex],
                let line = column.lineIndex(containing: place.utf16Offset)
            else {
                probe = nil
                return
            }
            let columnY = column.lines[line].top
            probe = (place.chapterIndex, columnY, block.stripY(columnY) - controller.scrollView.contentOffset.y)
        }

        /// The probe's screen y moved by exactly the scroll, whatever the strip did.
        private func checkProbe(_ controller: ScrollReaderController, moved: CGFloat) {
            guard let probe, let block = controller.strip.block(chapter: probe.chapter) else {
                pickProbe(controller)
                return
            }
            let screenY = block.stripY(probe.columnY) - controller.scrollView.contentOffset.y
            maximumDrift = max(maximumDrift, abs(screenY - (probe.screenY - moved)))
            self.probe?.screenY = screenY
            // Far off screen, a new probe nearer the place.
            if abs(screenY) > 4 * controller.scrollView.bounds.height { pickProbe(controller) }
        }

        private func endPhase(_ controller: ScrollReaderController) {
            if phase == .down || phase == .up || phase == .scrub { report(controller) }
            switch phase {
            case .down:
                beginPhase(.up, controller)
            case .up:
                beginPhase(.jumps, controller)
                jumps = jumpPlaces(controller)
                Self.logger.info(
                    "Bench jumps to: \(self.jumps.map { "\($0.chapterIndex):\($0.utf16Offset)" }.joined(separator: ", "), privacy: .public)"
                )
            case .jumps where Self.runsScrub:
                logJumps()
                beginPhase(.scrub, controller)
                scrubState = .choosing
            case .jumps, .scrub, .done:
                finish(controller)
            }
        }

        private func report(_ controller: ScrollReaderController) {
            let sorted = frames.sorted()
            guard !sorted.isEmpty else {
                Self.logger.info("Bench \(self.phase.rawValue, privacy: .public): no frames")
                return
            }
            let p50 = sorted[sorted.count / 2]
            let p95 = sorted[Int((Double(sorted.count - 1) * 0.95).rounded())]
            if phase == .down || phase == .up { scrollP95[phase] = p95 }
            let maximum = sorted[sorted.count - 1]
            let over8 = frames.filter { $0 > 8.3 }.count
            let over16 = frames.filter { $0 > 16.7 }.count
            let place = controller.livePlace.map { "\($0.chapterIndex):\($0.utf16Offset)" } ?? "none"
            Self.logger.info(
                """
                Bench \(self.phase.rawValue, privacy: .public): frames \(sorted.count), p50 \(p50, format: .fixed(precision: 2)) ms, \
                p95 \(p95, format: .fixed(precision: 2)) ms, max \(maximum, format: .fixed(precision: 2)) ms, \
                over 8.3 ms \(over8), over 16.7 ms \(over16), most slices made in one frame \(self.mostSlices), \
                shifts \(controller.shiftCount - self.shiftsAtStart), max probe drift \(self.maximumDrift, format: .fixed(precision: 3)) pt, \
                most blocks attached \(self.mostBlocks), live slices \(controller.scrollView.live.count), ended at \(place, privacy: .public)
                """)
            let slowest = parts.sorted { $0.offset + $0.layout + $0.commit > $1.offset + $1.layout + $1.commit }.prefix(6)
            let described = slowest.map {
                String(format: "%.1f+%.1f+%.1f ms (%d made)", $0.offset, $0.layout, $0.commit, $0.made)
            }
            let withSlice = parts.filter { $0.made > 0 }.map { $0.offset + $0.layout + $0.commit }
            let without = parts.filter { $0.made == 0 }.map { $0.offset + $0.layout + $0.commit }
            Self.logger.info(
                """
                Bench \(self.phase.rawValue, privacy: .public) slowest (offset+layout+commit): \(described.joined(separator: ", "), privacy: .public); \
                frames making a slice \(withSlice.count), mean \(Self.mean(withSlice), format: .fixed(precision: 2)) ms; \
                others \(without.count), mean \(Self.mean(without), format: .fixed(precision: 2)) ms
                """)
            Self.logger.info(
                """
                Bench \(self.phase.rawValue, privacy: .public) slices: blank-slice frames \(self.blankFrames), \
                slices drawn on the main actor per frame max \(self.drawnNow.max() ?? 0), total \(self.drawnNow.reduce(0, +))
                """)
            guard phase == .scrub else { return }
            stopObservingSlowFrames()
            logSlowCase(controller)
            let reference = max(scrollP95[.down] ?? 0, scrollP95[.up] ?? 0)
            let ratio = reference > 0 ? p95 / reference : 0
            let passes = behindFrames == 0 && maximumDrift < 0.5
            let total = frames.reduce(0, +)
            Self.logger.info(
                """
                Bench scrub: chapter \(self.scrubChapter ?? -1), no step cap, frames behind the slider \(self.behindFrames), \
                main-thread time \(total, format: .fixed(precision: 1)) ms over \(self.frames.count) frames, \
                renders started \(ScrollSliceView.rendersStarted - self.rendersAtStart.started), \
                skipped as canceled \(ScrollSliceView.rendersSkipped - self.rendersAtStart.skipped); \
                p95 \(p95, format: .fixed(precision: 2)) ms against the scroll phases' \(reference, format: .fixed(precision: 2)) ms \
                (down \(self.scrollP95[.down] ?? 0, format: .fixed(precision: 2)), up \(self.scrollP95[.up] ?? 0, format: .fixed(precision: 2))), \
                ratio \(ratio, format: .fixed(precision: 3)); \(passes ? "PASS" : "FAIL", privacy: .public) \
                (the text at the slider's place every frame, drift 0; blank-slice frames and slices drawn on the main actor are \
                reported above, a brief blank slice being preferred to lag)
                """)
            // design.md §10's frame budget, which decision 31 (no per-frame cap) trades for exact
            // following: reported on its own, never folded into the PASS above.
            let mostDrawn = drawnNow.max() ?? 0
            let withinBudget = blankFrames == 0 && mostDrawn <= 1 && ratio <= 1.1
            Self.logger.info(
                """
                Bench scrub frame budget (design §10: blank-slice frames 0, at most 1 slice drawn per frame, p95 within 10% \
                of the scroll phases): \(withinBudget ? "MET" : "MISSED", privacy: .public) (blank-slice frames \(self.blankFrames), \
                most drawn in a frame \(mostDrawn), p95 ratio \(ratio, format: .fixed(precision: 3)); decision 31 accepts a miss, \
                120 Hz frame times are an M8 device check)
                """)
        }

        private func observeSlowFrames(_ controller: ScrollReaderController) {
            guard slowObserver == nil else { return }
            // After Core Animation's commit observer (order 2,000,000).
            let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_100_000) {
                [weak self, weak controller] _, _ in
                MainActor.assumeIsolated {
                    guard let self, let controller, self.recordsSlowPlace else { return }
                    self.recordsSlowPlace = false
                    self.slowPlaces.append(controller.scrollView.contentOffset.y - controller.shiftTotal)
                }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            slowObserver = observer
        }

        private func stopObservingSlowFrames() {
            if let slowObserver { CFRunLoopRemoveObserver(CFRunLoopGetMain(), slowObserver, .commonModes) }
            slowObserver = nil
            recordsSlowPlace = false
        }

        /// The slow case (decision 44): how far the text moved each frame between the first
        /// and the last sample, against one sample's step, and the frames it stood still.
        private func logSlowCase(_ controller: ScrollReaderController) {
            guard slowPlaces.count > 2, let chapter = scrubChapter, let range = controller.scrubRange(of: chapter) else { return }
            let step = CGFloat(Self.slowQuantum) * (range.upperBound - range.lowerBound)
            let moves = zip(slowPlaces.dropFirst(), slowPlaces).map { abs($0 - $1) }
            // From the first move to the last: the drag itself, not its wait for the first pixel.
            guard let first = moves.firstIndex(where: { $0 >= 0.25 }), let last = moves.lastIndex(where: { $0 >= 0.25 }) else {
                Self.logger.info("Bench scrub slow: the text never moved")
                return
            }
            let during = moves[first...last]
            let still = during.filter { $0 < 0.25 }.count
            let moving = during.filter { $0 >= 0.25 }
            let mean = moving.reduce(0, +) / CGFloat(max(moving.count, 1))
            Self.logger.info(
                """
                Bench scrub slow: samples \(self.slowSamples) over \(self.slowPlaces.count) frames, one sample's step \(step, format: .fixed(precision: 1)) pt; \
                frames from the first move to the last \(during.count), still frames among them \(still), \
                move per frame max \(during.max() ?? 0, format: .fixed(precision: 1)) pt, mean of moving frames \(mean, format: .fixed(precision: 1)) pt
                """)
        }

        // MARK: - Jumps

        /// A chapter's start, the middle of the largest chapter attached, a far chapter.
        private func jumpPlaces(_ controller: ScrollReaderController) -> [TextPosition] {
            let count = max(controller.reader.chapterCount, 1)
            let here = controller.livePlace?.chapterIndex ?? 0
            let start = TextPosition(chapterIndex: min(here + 1, count - 1))
            let largest = controller.blocks.values.max { $0.chapter.text.length < $1.chapter.text.length }
            let middle = largest.map { TextPosition(chapterIndex: $0.index, utf16Offset: $0.chapter.text.length / 2) } ?? start
            let far = TextPosition(chapterIndex: (here + count / 2) % count)
            return [start, middle, far]
        }

        private func jump(_ controller: ScrollReaderController) {
            if let started = jumpStart {
                jumpFrames += 1
                // A target already rendered (its slices were live) shows at this frame.
                if jumpDrawn == nil, let target = jumpTarget, isShown(target.chapterIndex, in: controller) {
                    jumpDrawn = CACurrentMediaTime()
                }
                if let drawn = jumpDrawn {
                    jumpTimes.append((drawn - started) * 1000)
                } else if jumpFrames > Self.maximumJumpFrames {
                    jumpTimes.append(-1)
                } else {
                    return
                }
                jumpStart = nil
                jumpDrawn = nil
                jumpFrames = 0
                return
            }
            // A pause between jumps, so each starts from rest.
            jumpFrames += 1
            guard jumpFrames > 30 else { return }
            jumpFrames = 0
            guard !jumps.isEmpty else {
                endPhase(controller)
                return
            }
            let target = jumps.removeFirst()
            jumpTarget = target
            ScrollSliceView.drawnHook = { [weak self, weak controller] view in
                guard let self, let controller, jumpStart != nil, jumpDrawn == nil,
                    controller.scrollView.live.contains(where: { $0.key.chapter == target.chapterIndex && $0.value === view })
                else { return }
                jumpDrawn = CACurrentMediaTime()
            }
            jumpStart = CACurrentMediaTime()
            controller.show(target, mark: nil)
        }

        /// A slice of the chapter is on screen with its image.
        private func isShown(_ chapter: Int, in controller: ScrollReaderController) -> Bool {
            let bounds = controller.scrollView.bounds
            return controller.scrollView.live.contains { key, view in
                key.chapter == chapter && view.layer.contents != nil && view.frame.intersects(bounds)
            }
        }

        private func logJumps() {
            ScrollSliceView.drawnHook = nil
            guard !jumpTimes.isEmpty else { return }
            let times = jumpTimes.map { $0 < 0 ? "not drawn" : String(format: "%.1f ms", $0) }
            Self.logger.info("Bench jumps: \(times.joined(separator: ", "), privacy: .public)")
            jumpTimes = []
        }

        private func finish(_ controller: ScrollReaderController) {
            phase = .done
            isMoving = false
            measuresScrubFrames = false
            link?.invalidate()
            link = nil
            logJumps()
            let scale = controller.traitCollection.displayScale
            let backing = controller.scrollView.live.values.reduce(0) { total, view in
                total + view.bounds.width * view.bounds.height * scale * scale * 4
            }
            let end = Self.footprint()
            footprintPeak = max(footprintPeak, end)
            Self.logger.info(
                """
                Bench memory: phys_footprint start \(Self.megabytes(self.footprintStart)) MB, peak \(Self.megabytes(self.footprintPeak)) MB, \
                end \(Self.megabytes(end)) MB; live slices \(controller.scrollView.live.count), backing \(Double(backing) / 1_048_576, format: .fixed(precision: 1)) MB; \
                chapters attached \(controller.strip.blocks.count), prepared \(controller.chapters.count)
                """)
            controller.bench = nil
        }

        // MARK: - Scrub

        private func scrub(_ controller: ScrollReaderController, at time: CFTimeInterval) {
            switch scrubState {
            case .choosing:
                guard let place = controller.placeChapter else {
                    endPhase(controller)
                    return
                }
                let chapter = longEnough(place, controller) ? place : largestChapter(controller) ?? place
                if chapter != place { controller.show(TextPosition(chapterIndex: chapter), mark: nil) }
                scrubState = .showing(chapter: chapter, frames: 0)
            case .showing(let chapter, let frames):
                let ready = controller.target == nil && controller.placeChapter == chapter && controller.isAtRest
                guard ready, frames >= 30 else {
                    scrubState = frames > Self.maximumJumpFrames ? .catchingUp(frames: 0) : .showing(chapter: chapter, frames: frames + 1)
                    if frames > Self.maximumJumpFrames { Self.logger.info("Bench scrub: chapter \(chapter) not shown") }
                    return
                }
                beginScrub(chapter, controller, at: time)
            case .scripted(let chapter, let start, let events):
                // The latest event due by this frame, at 120 a second: UIKit hands a finger's
                // touches over once per display frame, coalescing the ones in between.
                let due = Int(((time - start) * Self.scrubEventRate).rounded(.down)) + 1
                let t = Double(due - 1) / Self.scrubEventRate
                let isSlow = t >= Self.slowStart
                if due > events {
                    let fraction = Self.scripted(t)
                    // A finger that did not move to another pixel sends nothing.
                    if fraction != lastFed {
                        lastFed = fraction
                        controller.scrub(to: fraction)
                        if isSlow { slowSamples += 1 } else if controller.scrubTarget != nil { behindFrames += 1 }
                    }
                }
                if isSlow {
                    observeSlowFrames(controller)
                    recordsSlowPlace = true
                }
                scrubState =
                    Double(due) / Self.scrubEventRate > Self.scriptLength
                    ? .catchingUp(frames: 0) : .scripted(chapter: chapter, start: start, events: max(due, events))
            case .catchingUp(let frames):
                guard controller.isScrubbing else {
                    endPhase(controller)
                    return
                }
                guard controller.scrubTarget == nil || frames > Self.maximumJumpFrames else {
                    scrubState = .catchingUp(frames: frames + 1)
                    return
                }
                measuresScrubFrames = false
                controller.endScrub(moved: true)
                endPhase(controller)
            }
        }

        private func beginScrub(_ chapter: Int, _ controller: ScrollReaderController, at time: CFTimeInterval) {
            scrubChapter = chapter
            let range = controller.scrubRange(of: chapter)
            let screens = range.map { ($0.upperBound - $0.lowerBound) / max(controller.scrollView.bounds.height, 1) } ?? 0
            Self.logger.info(
                "Bench scrub start: chapter \(chapter), range \(screens, format: .fixed(precision: 1)) screens, no step cap"
            )
            rendersAtStart = (ScrollSliceView.rendersStarted, ScrollSliceView.rendersSkipped)
            frames = []
            parts = []
            drawnNow = []
            blankFrames = 0
            behindFrames = 0
            lastFed = Self.scripted(0)
            slowSamples = 0
            slowPlaces = []
            maximumDrift = 0
            shiftsAtStart = controller.shiftCount
            mostBlocks = controller.strip.blocks.count
            pickProbe(controller)
            controller.beginScrub()
            measuresScrubFrames = true
            controller.scrub(to: Self.scripted(0))
            scrubState = .scripted(chapter: chapter, start: time, events: 1)
        }

        /// The script's length in seconds: up over 1 s, back to 0.3 over 0.5 s, to the end
        /// within 0.1 s, then the slow case for 1 s.
        private static let scriptLength = 2.6
        /// When the slow case starts.
        static let slowStart = 1.6
        /// The slow case's finger: a thousandth of the range per pixel of the track (about
        /// 1/3 point on a 3x screen), 1.5% of the range a second, so a new pixel every 67 ms
        /// (4 frames at 60 Hz, 8 at 120 Hz).
        static let slowQuantum = 0.001
        static let slowRate = 0.015

        /// Where the script has the scrub at `t` seconds, a fraction of the range.
        static func scripted(_ t: Double) -> Double {
            switch t {
            case ..<1: max(t, 0)
            case ..<1.5: 1 - 0.7 * (t - 1) / 0.5
            case ..<1.6: 0.3 + 0.7 * (t - 1.5) / 0.1
            case ..<2.6: 1 - ((t - slowStart) * slowRate / slowQuantum).rounded(.down) * slowQuantum
            default: 1 - slowRate
            }
        }

        /// The chapter's range is at least `shortestScrub` screens.
        private func longEnough(_ chapter: Int, _ controller: ScrollReaderController) -> Bool {
            guard let range = controller.scrubRange(of: chapter) else { return false }
            return range.upperBound - range.lowerBound >= Self.shortestScrub * controller.scrollView.bounds.height
        }

        private func largestChapter(_ controller: ScrollReaderController) -> Int? {
            controller.blocks.values.max { $0.chapter.text.length < $1.chapter.text.length }?.index
        }

        /// A frame of the scrub's display link: the offset moved; timed as the scroll's are.
        func scrubFrameApplied(_ start: FrameStart, _ controller: ScrollReaderController) {
            guard measuresScrubFrames else { return }
            measure(start, controller)
        }

        // MARK: - Memory

        /// The process's footprint as Xcode's memory gauge and the jetsam limit count it.
        static func footprint() -> UInt64 {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            return result == KERN_SUCCESS ? info.phys_footprint : 0
        }

        private static func mean(_ values: [Double]) -> Double {
            values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
        }

        private static func megabytes(_ bytes: UInt64) -> String {
            String(format: "%.1f", Double(bytes) / 1_048_576)
        }
    }

    extension ScrollReaderController {
        /// Starts the bench once per process when asked, two seconds after the first rest.
        func startBenchIfAsked() {
            guard !ScrollBench.hasRun, isAttached, DebugLaunch.runsScrollBench(.standard) else { return }
            ScrollBench.hasRun = true
            let bench = ScrollBench(controller: self)
            self.bench = bench
            Task {
                try? await Task.sleep(for: .seconds(2))
                bench.start()
            }
        }
    }
#endif
