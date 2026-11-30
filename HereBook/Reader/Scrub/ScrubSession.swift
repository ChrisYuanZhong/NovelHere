import CoreGraphics
import Foundation

/// The scrubber's haptics trigger (design.md §1.9): each change plays one feedback in the
/// bottom bar, which owns all three. `serial` keeps two of the same kind apart.
struct ScrubFeedback: Equatable {
    enum Kind: Equatable {
        case none
        /// The hold turned the capsule into the scrubber (H1).
        case began
        /// The page shown stepped (H2).
        case step
        /// The slider arrived at the chapter's real start or end (H3).
        case start, end
    }

    private(set) var serial = 0
    private(set) var kind = Kind.none

    mutating func play(_ kind: Kind) {
        serial += 1
        self.kind = kind
    }
}

/// What the stretched track shows (`ScrubTrackView`): the dot's place on the line (nil
/// hides it, while the page's number is not known), the label, and the value VoiceOver
/// would read.
struct ScrubDisplay: Equatable {
    var dotFraction: Double?
    var label: String
    var accessibilityValue: String?
}

/// One scrub, from the hold to the lift, as a pure reducer (design.md §1.7): the reader's
/// model applies its effects to the surface and publishes its feedback and display, so the
/// transitions are tested without UIKit.
struct ScrubSession: Equatable {
    enum Effect: Equatable {
        /// The text moved for the first time: it stops following the voice.
        case stopFollowing
        /// Show this place: a page index, or a fraction of the range.
        case scrub(to: Double)
        /// The scrub is over; `moved`: the place moves to what is shown.
        case end(moved: Bool)
    }

    /// At most one step tick per this many seconds; the page still advances.
    static let tickSpacing: TimeInterval = 0.04

    private(set) var span: ScrubSpan
    /// Nil while the position is not known ("… / …"): the finger's travel is discarded.
    private(set) var tracker: ScrubTracker?
    private(set) var feedback: ScrubFeedback
    /// The text moved during the scrub.
    private(set) var hasMoved = false
    private(set) var isEnded = false
    /// Where the bar is, for the finger's room wherever it goes.
    private(set) var bar: ScrubBar
    /// The finger's last x (the capsule's center until the first drag event).
    private(set) var fingerX: CGFloat
    /// A drag event has told where the finger really is.
    private var isFingerKnown = false
    private var lastTick: TimeInterval?

    /// The hold was recognized over the capsule, whose center stands for the finger (a long
    /// press reports no place): the session starts with the `.began` feedback.
    static func begin(span: ScrubSpan, fingerX: CGFloat, bar: ScrubBar, after previous: ScrubFeedback = ScrubFeedback())
        -> ScrubSession
    {
        var feedback = previous
        feedback.play(.began)
        return ScrubSession(
            span: span, tracker: Self.tracker(for: span, room: bar.room(atX: fingerX), anchoredAt: nil),
            feedback: feedback, bar: bar, fingerX: fingerX)
    }

    private init(span: ScrubSpan, tracker: ScrubTracker?, feedback: ScrubFeedback, bar: ScrubBar, fingerX: CGFloat) {
        self.span = span
        self.tracker = tracker
        self.feedback = feedback
        self.bar = bar
        self.fingerX = fingerX
    }

    private static func tracker(for span: ScrubSpan, room: ScrubRoom, anchoredAt x: CGFloat?) -> ScrubTracker? {
        guard let position = span.position else { return nil }
        return ScrubTracker(
            unit: span.unit, start: position, upperBound: span.upperBound, reachable: span.reachable,
            startIsFinal: span.startIsFinal, endIsFinal: span.endIsFinal, room: room, anchoredAt: x)
    }

    /// The finger moved to `x` at `now` (seconds). The first drag event anchors the
    /// tracker where the drag started (`startX`, the finger's place when the hold was
    /// recognized), so the travel since then counts; without it, at `x`, and nothing moves.
    mutating func move(toX x: CGFloat, from startX: CGFloat? = nil, now: TimeInterval) -> [Effect] {
        guard !isEnded else { return [] }
        fingerX = x
        isFingerKnown = true
        guard var tracker else { return [] }
        if tracker.lastX == nil {
            let anchor = startX ?? x
            tracker.anchor(atX: anchor, room: bar.room(atX: anchor))
            self.tracker = tracker
            guard anchor != x else { return [] }
        }
        let before = (value: tracker.value, page: tracker.page)
        let event = tracker.move(toX: x, rightToLeft: bar.rightToLeft)
        self.tracker = tracker
        var effects: [Effect] = []
        let target: Double? =
            switch tracker.unit {
            case .pages: tracker.page != before.page ? tracker.page.map(Double.init) : nil
            case .fraction: tracker.value != before.value ? tracker.value : nil
            }
        if let target {
            if !hasMoved {
                hasMoved = true
                effects.append(.stopFollowing)
            }
            effects.append(.scrub(to: target))
        }
        switch event {
        case .step:
            if lastTick.map({ now - $0 >= Self.tickSpacing }) ?? true {
                lastTick = now
                feedback.play(.step)
            }
        case .reachedStart:
            lastTick = now
            feedback.play(.start)
        case .reachedEnd:
            lastTick = now
            feedback.play(.end)
        case nil:
            break
        }
        return effects
    }

    /// The surface reports its span again (a pagination or column report, or a rest). A
    /// span of another chapter is ignored. In pages the bounds grow and the value stays; in
    /// fractions the value is read from the span, since the text held still; a first known
    /// position starts tracking from where the finger is now.
    mutating func spanChanged(_ span: ScrubSpan) -> [Effect] {
        guard !isEnded, span.chapterIndex == self.span.chapterIndex, span.unit == self.span.unit else { return [] }
        self.span = span
        let room = bar.room(atX: fingerX)
        guard var tracker else {
            self.tracker = Self.tracker(for: span, room: room, anchoredAt: isFingerKnown ? fingerX : nil)
            return []
        }
        guard span.position != nil else { return [] }
        tracker.startIsFinal = span.startIsFinal
        tracker.setBounds(upperBound: span.upperBound, reachable: span.reachable, endIsFinal: span.endIsFinal, room: room)
        if tracker.unit == .fraction, let position = span.position { tracker.setValue(position) }
        self.tracker = tracker
        return []
    }

    /// The finger lifted, or something ended the scrub: `.end(moved:)` once, nothing after.
    mutating func end() -> [Effect] {
        guard !isEnded else { return [] }
        isEnded = true
        return [.end(moved: hasMoved)]
    }

    /// What the track shows now.
    var display: ScrubDisplay {
        guard let tracker else {
            return ScrubDisplay(dotFraction: nil, label: span.label, accessibilityValue: nil)
        }
        switch tracker.unit {
        case .pages:
            return ScrubDisplay(
                dotFraction: tracker.dotFraction, label: span.label(page: tracker.page),
                accessibilityValue: span.accessibilityValue(page: tracker.page))
        case .fraction:
            // While the column is complete the label is the dot's own fraction; while it is
            // not, the place's share of the text, as the span last reported it.
            let isComplete = span.startIsFinal && span.endIsFinal
            let shown = isComplete ? tracker.value : (span.shownFraction ?? tracker.value)
            let label = ScrubSpan.percent(shown, fits: tracker.upperBound == 0)
            return ScrubDisplay(dotFraction: tracker.dotFraction, label: label, accessibilityValue: label)
        }
    }
}
