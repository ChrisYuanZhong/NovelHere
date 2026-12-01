import CoreGraphics
import Foundation
import Testing
@testable import HereBook

/// The scrolling reader's text on its way to the slider's place (requests-5 decision 44): at
/// once when places come every frame, a share of the step every frame when they come every
/// few frames, never a whole step followed by still frames, and always ending exactly at the
/// slider's place.
struct ScrubGlideTests {
    static let frame: TimeInterval = 1.0 / 120

    /// A glide begun at 0 whose first place has already come and gone, so the next place's
    /// step is timed by the finger's pace alone.
    static func settled(at place: CGFloat = 1_000, now: TimeInterval = 1) -> ScrubGlide {
        var glide = ScrubGlide(at: place, now: now - 1)
        _ = glide.retarget(place, now: now, frame: frame)
        #expect(glide.isSettled)
        return glide
    }

    /// A fast finger: a place every frame is shown in its own frame, whole (decision 31: no
    /// lag).
    @Test func placesEveryFrameAreShownAtOnce() {
        var glide = Self.settled()
        var now: TimeInterval = 1
        for k in 1...30 {
            now += Self.frame
            let place = 1_000 + CGFloat(k) * 40
            #expect(glide.retarget(place, now: now, frame: Self.frame) == place)
            #expect(glide.isSettled)
        }
    }

    /// A slow finger: a 16-point step every 4 frames moves 4 points a frame, every frame, and
    /// is there as the next place is due.
    @Test func placesEveryFewFramesAreSpreadOverThem() {
        var glide = Self.settled()
        var shown: [CGFloat] = [1_000]
        for k in 1...5 {
            let at = 1 + Double(4 * k) * Self.frame
            shown.append(glide.retarget(1_000 + CGFloat(k) * 16, now: at, frame: Self.frame))
            for j in 1...3 {
                shown.append(glide.advance(now: at + Double(j) * Self.frame, frame: Self.frame))
            }
        }
        let moves = zip(shown.dropFirst(), shown).map { $0 - $1 }
        #expect(moves.count == 20)
        for move in moves { #expect(abs(move - 4) < 1e-6) }
        #expect(glide.isSettled)
        #expect(glide.shown == 1_080)
    }

    /// The text always ends exactly at the slider's place, at most `longest` after the
    /// finger stopped, however long the finger rested before its last move.
    @Test func itEndsExactlyAtTheSlidersPlaceWithinTheLongestStep() {
        var glide = Self.settled()
        let stop: TimeInterval = 5
        _ = glide.retarget(1_337.4, now: stop, frame: Self.frame)
        #expect(!glide.isSettled)
        var now = stop
        while !glide.isSettled {
            now += Self.frame
            _ = glide.advance(now: now, frame: Self.frame)
            #expect(now - stop <= ScrubGlide.longest + Self.frame)
        }
        #expect(glide.shown == 1_337.4)
    }

    /// A new place mid-step starts from where the text is shown, so the text never jumps
    /// back or skips ahead of its own path.
    @Test func aNewPlaceMidStepStartsFromWhereTheTextIs() {
        var glide = Self.settled()
        _ = glide.retarget(1_100, now: 1 + 8 * Self.frame, frame: Self.frame)
        let midway = glide.advance(now: 1 + 10 * Self.frame, frame: Self.frame)
        #expect(midway > 1_000 && midway < 1_100)
        let next = glide.retarget(1_050, now: 1 + 12 * Self.frame, frame: Self.frame)
        // The new step, back toward 1,050 over 4 frames, starts at the shown place.
        #expect(abs(next - (midway + (1_050 - midway) / 4)) < 1e-6)
    }

    /// A drag's first place (the slop's travel since touch-down) glides over `longest` instead
    /// of jumping, and the second, a frame later, is shown whole.
    @Test func aDragsFirstPlaceGlidesThenTheFingerLeads() {
        var glide = ScrubGlide(at: 500, now: 2)
        let first = glide.retarget(1_250, now: 2, frame: Self.frame)
        #expect(first > 500 && first < 1_250)
        #expect(abs(first - (500 + 750 * CGFloat(Self.frame / ScrubGlide.longest))) < 1e-6)
        #expect(glide.retarget(1_300, now: 2 + Self.frame, frame: Self.frame) == 1_300)
    }

    /// A display frame in the same instant as the place it follows shows the same place: the
    /// step's first share is never counted twice.
    @Test func aFrameInTheSameInstantAddsNothing() {
        var glide = Self.settled()
        let shown = glide.retarget(1_160, now: 1 + 10 * Self.frame, frame: Self.frame)
        #expect(glide.advance(now: 1 + 10 * Self.frame, frame: Self.frame) == shown)
    }

    @Test func finishingGoesToTheSlidersPlace() {
        var glide = Self.settled()
        _ = glide.retarget(2_000, now: 1.05, frame: Self.frame)
        #expect(glide.finish() == 2_000)
        #expect(glide.isSettled)
    }
}
