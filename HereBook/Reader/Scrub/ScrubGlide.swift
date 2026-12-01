import CoreGraphics
import Foundation

/// The scrolling reader's text on its way to the slider's place, as a pure value
/// (requests-5 decision 44: the text tracks the slider exactly and moves continuously).
///
/// The finger's place reaches the app in whole pixels, and the scrubber multiplies each one
/// by its gain: in a 20-screen chapter one pixel of finger travel is about 17 points of text.
/// A fast finger brings a new place every frame, so the text moved every frame anyway; a
/// slow one brings one every few frames, and setting the offset straight to each place made
/// the text jump a whole step and then stand still until the next.
///
/// So each new place is reached over the time the finger took to bring it: as long as the
/// interval since the place before, at least one frame and at most `longest`. A finger that
/// brings a place every frame gets it at once, in the same frame (no lag, decision 31); a
/// slow one gets the text moving a share of the step every frame, arriving as the next place
/// is due. Wherever the finger stops, the text ends exactly at the slider's place, at most
/// `longest` later. Places are relative to the scrubbed chapter's block, which joins above
/// move.
struct ScrubGlide: Equatable {
    /// The longest a step is spread over: a finger slower than a pixel per 100 ms still steps,
    /// but never waits more than this for the text.
    static let longest: TimeInterval = 0.1

    /// Where the text is shown, and the slider's place it is going to.
    private(set) var shown: CGFloat
    private(set) var target: CGFloat
    /// This step's start: where it began, when its first frame would have been shown, and how
    /// long it takes.
    private var from: CGFloat
    private var start: TimeInterval
    private var duration: TimeInterval
    /// When the last place came.
    private var lastPlace: TimeInterval

    /// The scrub began at `now` with the text at `place`. The first place the finger brings
    /// counts as coming `longest` after the one before, so a drag's first move (the slop's
    /// travel, gathered since touch-down) glides rather than jumps.
    init(at place: CGFloat, now: TimeInterval) {
        shown = place
        target = place
        from = place
        start = now
        duration = 0
        lastPlace = now - Self.longest
    }

    /// The text is at the slider's place.
    var isSettled: Bool { shown == target }

    /// The finger brought a new place at `now` (`frame`: the display's frame time). The step
    /// from where the text is takes the time since the place before (at least a frame, at
    /// most `longest`), and its first frame is shown now. Returns the place to show.
    mutating func retarget(_ place: CGFloat, now: TimeInterval, frame: TimeInterval) -> CGFloat {
        let since = now - lastPlace
        lastPlace = now
        target = place
        from = shown
        duration = min(max(since, frame), Self.longest)
        start = now - frame
        return advance(now: now, frame: frame)
    }

    /// A display frame at `now`: the place to show. Within half a frame of the step's end
    /// the text is there, so timing jitter never leaves a sliver for one more frame.
    mutating func advance(now: TimeInterval, frame: TimeInterval) -> CGFloat {
        guard shown != target else { return shown }
        let elapsed = now - start
        if elapsed >= duration - frame / 2 {
            shown = target
        } else {
            shown = from + (target - from) * CGFloat(max(elapsed, 0) / duration)
        }
        return shown
    }

    /// The scrub ends: the text goes to the slider's place at once.
    mutating func finish() -> CGFloat {
        shown = target
        return shown
    }
}
