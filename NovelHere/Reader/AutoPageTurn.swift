import SwiftUI
import UIKit

extension ReaderModel {
    /// The view cancels this task on stop, a speed change, a sheet or a switch to scrolling.
    func turnPages(every interval: Double) async {
        var start = CACurrentMediaTime()
        while autoTurning && !Task.isCancelled {
            let remaining = interval - (CACurrentMediaTime() - max(start, touch.lastActivity))
            if remaining > 0 {
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                continue
            }
            start = CACurrentMediaTime()
            guard canStartAutoTurn, touch.isQuiet(at: start), !isBarHeld,
                let pages = surface as? PagedReaderController, !pages.isMenuUp,
                !pages.isAnimatingTurn, !pages.isUserTurning, !pages.isScrubbing,
                pages.waiting == nil, pages.current?.shown != nil else { continue }
            if !pages.turnPage(forward: true) { autoTurning = false }
        }
    }
}

/// Keep the fraction of a pixel between frames. The strip can shift when a chapter
/// joins above it, so the next delta always starts from the scroll view's live offset.
struct AutoScrollMotion {
    var seconds = 30.0
    var lastFrame: Double?
    var lastRest = 0.0
    var moved = false
    private var remainder = 0.0

    mutating func distance(at time: Double, height: Double, scale: Double) -> Double {
        defer { lastFrame = time }
        guard let lastFrame else { return 0 }
        let elapsed = min(0.1, max(0, time - lastFrame))
        remainder += elapsed * height / seconds
        let distance = (remainder * scale).rounded(.down) / scale
        remainder -= distance
        return distance
    }
}

extension ScrollReaderController {
    func setAutoScroll(_ seconds: Double?) {
        guard let seconds else {
            guard let link = autoLink else { return }
            link.invalidate()
            autoLink = nil
            let moved = autoScroll.moved
            autoScroll = AutoScrollMotion()
            // Report the last partial screen outside the representable's update.
            if moved {
                Task { @MainActor [weak self] in
                    guard let self, isAttached, isAtRest else { return }
                    settle()
                }
            }
            return
        }
        autoScroll.seconds = seconds
        guard autoLink == nil else { return }
        autoLink = ScrollDisplayLink.make(for: self, name: "Auto Page Turn") { controller, link in
            controller.advanceScroll(at: link.timestamp)
        }
    }

    private func advanceScroll(at time: Double) {
        guard isAttached, reader.autoTurning, reader.canStartAutoTurn, isContinuous,
            isAtRest, !isMenuUp, reader.touch.fingersDown == 0, !reader.isBarHeld,
            view.window != nil, let geometry, target == nil, textCheck == nil,
            stripLayout == layoutCount, let last = strip.blocks.last else {
            autoScroll.lastFrame = nil
            return
        }
        let top = scrollView.contentOffset.y
        let end = geometry.maxOffset(in: strip, room: bottomRoom)
        guard top < end else {
            // A partially laid out chapter or an incoming neighbor can still extend the strip.
            if last.extent.tail != nil && (last.chapter + 1 == reader.chapterCount || failed.refuses(last.chapter + 1)) {
                reader.autoTurning = false
            }
            return
        }
        let delta = autoScroll.distance(
            at: time, height: geometry.band.height, scale: view.traitCollection.displayScale)
        guard delta > 0 else { return }
        if !autoScroll.moved {
            reader.surfaceBeganMoving()
            autoScroll.moved = true
            autoScroll.lastRest = time
        }
        keepsAnchor = false
        setOffset(min(end, top + delta))
        // Keep the title, bookmarks and saved progress current on long uninterrupted runs.
        if time - autoScroll.lastRest >= 3 || placeChapter != reader.chapterIndex {
            settle()
            autoScroll.lastRest = time
        }
    }
}

/// A stack of pages with the same native glyphs as the listening controls.
struct AutoTurnSymbol: View {
    let running: Bool

    var body: some View {
        Image(systemName: "square.stack")
            .overlay {
                Image(systemName: running ? "stop.fill" : "play.fill")
                    .scaleEffect(0.42)
                    .offset(y: 2.5)
            }
            .accessibilityHidden(true)
    }
}

struct AutoTurnLabel: View {
    let running: Bool

    var body: some View {
        Label {
            if running { Text("Stop Auto Page Turn") } else { Text("Start Auto Page Turn") }
        } icon: {
            AutoTurnSymbol(running: running)
        }
    }
}
