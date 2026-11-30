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
    ///
    /// It logs, under the category ScrollBench, the frames' p50, p95 and max, the frames over
    /// 8.3 and 16.7 ms, the most slices made in one frame, the shifts and the largest drift of
    /// a probe line across them (0 when the text holds still), the most blocks attached, the
    /// live slices and their backing, and `phys_footprint`. The stepped scroll never
    /// decelerates; a real fling is tried by hand.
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
            case down, up, jumps, done
        }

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
            case .done: link.invalidate()
            }
        }

        // MARK: - Scrolling

        private func beginPhase(_ phase: Phase, _ controller: ScrollReaderController) {
            self.phase = phase
            frames = []
            parts = []
            waits = 0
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
            let made = scrollView.slicesMade
            let shifted = controller.shiftTotal
            let start = CACurrentMediaTime()
            scrollView.contentOffset.y = requested
            let offsetSet = CACurrentMediaTime()
            scrollView.layoutIfNeeded()
            let laidOut = CACurrentMediaTime()
            CATransaction.flush()
            let end = CACurrentMediaTime()
            frames.append((end - start) * 1000)
            parts.append(
                ((offsetSet - start) * 1000, (laidOut - offsetSet) * 1000, (end - laidOut) * 1000, scrollView.slicesMade - made))
            mostSlices = max(mostSlices, scrollView.slicesMade - made)
            mostBlocks = max(mostBlocks, controller.strip.blocks.count)
            // What the scroll itself moved: the offset's change (UIScrollView keeps it on the
            // pixel grid) less the shifts that came with it.
            checkProbe(controller, moved: scrollView.contentOffset.y - old - (controller.shiftTotal - shifted))
            if frames.count % 30 == 0 { footprintPeak = max(footprintPeak, Self.footprint()) }
            if isFinished(controller) || frames.count >= Self.maximumFrames { endPhase(controller) }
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
            case .jumps, .done:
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
            if phase == .down || phase == .up { report(controller) }
            switch phase {
            case .down:
                beginPhase(.up, controller)
            case .up:
                beginPhase(.jumps, controller)
                jumps = jumpPlaces(controller)
                Self.logger.info(
                    "Bench jumps to: \(self.jumps.map { "\($0.chapterIndex):\($0.utf16Offset)" }.joined(separator: ", "), privacy: .public)"
                )
            case .jumps, .done:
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

        private func finish(_ controller: ScrollReaderController) {
            phase = .done
            isMoving = false
            ScrollSliceView.drawnHook = nil
            link?.invalidate()
            link = nil
            let times = jumpTimes.map { $0 < 0 ? "not drawn" : String(format: "%.1f ms", $0) }
            Self.logger.info("Bench jumps: \(times.joined(separator: ", "), privacy: .public)")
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
