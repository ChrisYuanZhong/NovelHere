import Foundation
import Listening
import ListeningCoordinator
import ListeningShared
import Storage
import Testing
@testable import NovelHere

/// Play with Other Apps in the app (decision 151): when the book's Live Activity starts,
/// changes and ends, and Book Volume's slider.
@MainActor
struct OtherAppsControlsTests {
    private typealias Shown = ListeningActivityAttributes.ContentState

    private let playing = Shown(title: "Alice", chapter: "I", isPlaying: true)
    private let paused = Shown(title: "Alice", chapter: "I", isPlaying: false)

    private func step(
        on: Bool = true, _ listening: Shown?, shown: Shown? = nil, canStart: Bool = true, declined: Bool = false
    ) -> BookLiveActivity.Step {
        BookLiveActivity.step(isOn: on, listening: listening, shown: shown, canStart: canStart, isDeclined: declined)
    }

    @Test func theActivityStartsWithAPlayInTheForeground() {
        #expect(step(playing) == .start(playing))
        #expect(step(paused) == .none)
        #expect(step(playing, canStart: false) == .none)
        #expect(step(playing, declined: true) == .none)
        #expect(step(on: false, playing) == .none)
        #expect(step(nil) == .none)
    }

    @Test func theActivityFollowsPlaybackUntilItEnds() {
        #expect(step(playing, shown: playing) == .none)
        // In the background too.
        #expect(step(paused, shown: playing, canStart: false) == .update(paused))
        #expect(step(nil, shown: paused) == .end)
        #expect(step(on: false, playing, shown: playing) == .end)
    }

    @Test func bookVolumeMovesOnItsGridAndCatchesInTheMiddle() {
        #expect(BookVolumeRow.snapped(0.9) == 0)
        #expect(BookVolumeRow.snapped(-0.9) == 0)
        #expect(BookVolumeRow.snapped(3.2) == 3)
        #expect(BookVolumeRow.snapped(-3.3) == -3.5)
        #expect(BookVolumeRow.snapped(40) == ListeningSettings.bookVolumeRange.upperBound)
        #expect(BookVolumeRow.snapped(-40) == ListeningSettings.bookVolumeRange.lowerBound)
        #expect(BookVolumeRow.text(3).contains("+3"))
        #expect(BookVolumeRow.text(0) != BookVolumeRow.text(0.5))
    }
}
