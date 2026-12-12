import CoreGraphics
import OSLog
import QuartzCore

// The hold-to-scrub chapter slider (design.md §1.7–§1.15): the bottom bar's hold or drag
// (requests-4 decision 28, `ScrubGesture`) starts a session, the finger's moves step the
// surface's text (by page, or by scroll), and the lift ends it with one save. The scrub moves
// only the text: the voice plays on, 回到朗读位置 appears once the listening sentence leaves
// the screen (requests-6 decision 47), read-along leaves the text alone while it lasts and
// for a second after (decision 48), and a scrub that moved the text is the user's move:
// read-along detaches until its rest decides (decisions 64, 73).
extension ReaderModel {
    #if DEBUG
    private static let scrubLogger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Scrub")
    private static let signposter = OSSignposter(subsystem: "com.chriszhong.NovelHere", category: "Reader")
    #endif

    /// A hold or a drag over the capsule opened the scrubber with the finger at `x` (screen
    /// coordinates), which the finger's travel is measured from. Opens only while reading,
    /// on a surface with a span (not while a jump waits for its chapter): the surface stops
    /// its own moves, the session starts with the `.began` haptic, and the bar morphs. False
    /// when nothing opens.
    @discardableResult
    func beginScrub(atX x: CGFloat, bar: ScrubBar) -> Bool {
        guard phase == .reading, !isScrubbing, let surface, let span = surface.scrubSpan() else { return false }
        surface.beginScrub()
        let session = ScrubSession.begin(
            span: span, fingerX: x, bar: bar, after: scrubFeedback, now: CACurrentMediaTime())
        scrubFingerMoved = CACurrentMediaTime()
        touch.beginHold(at: scrubFingerMoved)
        scrubSession = session
        if chapterSpan != span { chapterSpan = span }
        scrubFeedback = session.feedback
        scrubDisplay = session.display
        isScrubbing = true
        logScrub(session)
        return true
    }

    /// The finger moved to `x` (screen coordinates).
    func scrubMoved(toX x: CGFloat) {
        guard var session = scrubSession else { return }
        let now = CACurrentMediaTime()
        if x != session.fingerX { scrubFingerMoved = now }
        let effects = session.move(toX: x, now: now)
        scrubSession = session
        apply(effects)
        publish(session)
    }

    /// The finger lifted, the gesture was canceled, or something interrupted the scrub:
    /// the surface shows what it scrubbed to, reports and saves it once, and read-along
    /// waits a second from now. Idempotent.
    func endScrub() {
        guard var session = scrubSession else { return }
        let effects = session.end()
        scrubSession = nil
        touch.endHold(at: CACurrentMediaTime())
        isScrubbing = false
        scrubDisplay = nil
        apply(effects)
    }

    /// A surface's span changed (a pagination or column report, or a rest): VoiceOver's
    /// value follows it, and a scrub of the same chapter grows with it.
    func surfaceSpanChanged(_ span: ScrubSpan?) {
        guard let span else { return }
        if chapterSpan != span { chapterSpan = span }
        guard var session = scrubSession else { return }
        apply(session.spanChanged(span))
        scrubSession = session
        publish(session)
    }

    /// Something is about to lay the text out again or show another place (a rotation, a
    /// jump, bars pinned by VoiceOver): the scrub ends first, saved, and the bar comes back
    /// while the finger may still be down.
    func surfaceScrubInterrupted() {
        endScrub()
    }

    /// VoiceOver's "Position in Chapter" adjustment: a page (or a tenth of the chapter's
    /// range) forward or back, as one begin / scrub / end on the surface, so it saves once
    /// and counts as the user's move like a scrub (read-along detaches until its rest
    /// decides). No haptic.
    func adjustChapterPosition(forward: Bool) {
        guard phase == .reading, !isScrubbing, let surface, let span = surface.scrubSpan(),
            let position = span.position, span.upperBound > 0
        else { return }
        let step = span.unit == .pages ? 1 : 0.1
        let target = min(max(position + (forward ? step : -step), 0), span.reachable)
        guard target != position else { return }
        userMovedText("position in chapter")
        surface.beginScrub()
        surface.scrub(to: target)
        surface.endScrub(moved: true)
    }

    private func apply(_ effects: [ScrubSession.Effect]) {
        for effect in effects {
            switch effect {
            case .stopFollowing: userMovedText("scrub")
            case .scrub(let position): surface?.scrub(to: position)
            case .end(let moved): surface?.endScrub(moved: moved)
            }
        }
    }

    /// The haptics trigger when it changed; the display when the dot moved at least a
    /// quarter point on the line or the label changed, so a still finger renders nothing.
    private func publish(_ session: ScrubSession) {
        if session.feedback != scrubFeedback { scrubFeedback = session.feedback }
        let display = session.display
        if let old = scrubDisplay, old.label == display.label, old.accessibilityValue == display.accessibilityValue {
            let moved: Bool =
                switch (old.dotFraction, display.dotFraction) {
                case (let before?, let after?): abs(after - before) * Double(session.bar.track) >= 0.25
                case (nil, nil): false
                default: true
                }
            guard moved else { return }
        }
        scrubDisplay = display
        logScrub(session)
    }

    private func logScrub(_ session: ScrubSession) {
        #if DEBUG
        let page = session.tracker?.page.map { "\($0)" } ?? "-"
        let dot = session.display.dotFraction.map { String(format: "%.3f", $0) } ?? "-"
        Self.scrubLogger.debug("Scrub: page \(page, privacy: .public), dot \(dot, privacy: .public)")
        #endif
    }

    // MARK: - The bottom bar's cost (design.md §1.2 "Visibility")

    /// A tap is showing the controls: the DEBUG measures of the show start. Besides the
    /// bar's first layout (`bottomBarShown`), a one-shot run-loop observer after Core
    /// Animation's commit logs the whole frame's main-thread work from the tap ("Controls
    /// shown"), which reads the same whether the bar is made at the show or kept.
    func controlsWillShow() {
        #if DEBUG
        let start = ContinuousClock.now
        controlsShowRequested = start
        let logger = Self.logger
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 3_000_000) { _, _ in
            let milliseconds = (ContinuousClock.now - start) / .milliseconds(1)
            logger.debug("Controls shown: \(milliseconds, format: .fixed(precision: 2)) ms of main-thread work from the tap to the frame's commit")
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        #endif
    }

    /// The bottom bar was laid out for the first time since it was made: the DEBUG
    /// signpost "Bottom bar shown" (from the tap), over 8 ms being more than a 120 Hz frame.
    func bottomBarShown() {
        #if DEBUG
        guard let requested = controlsShowRequested else { return }
        controlsShowRequested = nil
        let milliseconds = (ContinuousClock.now - requested) / .milliseconds(1)
        Self.signposter.emitEvent("Bottom bar shown", "\(milliseconds, format: .fixed(precision: 2)) ms")
        Self.logger.debug("Bottom bar shown: \(milliseconds, format: .fixed(precision: 2)) ms after the tap")
        #endif
    }
}
