import Foundation
import ListeningContracts
import ListeningCoordinator
import Testing
@testable import HereBook

/// What the speed popover shows for the voice in use (design-2 §1.1, §1.10, C8).
struct SpeedSupportDisplayTests {
    /// A Fixed Speed voice: the whole range, the stored speed on the slider (never moved to
    /// 1×), and the note.
    @Test func fixedSpeedKeepsTheStoredSpeedWithTheNote() {
        let display = PlayerSpeedDisplay(support: .fixed, state: .paused, cloudCannotPlay: false)
        #expect(display.range == PlaybackRate.range)
        #expect(display.sliderValue(1.5) == 1.5)
        #expect(display.footnotes == [.fixedSpeed])
    }

    @Test func anAdjustableVoiceUsesItsRange() {
        let display = PlayerSpeedDisplay(support: .full, state: .paused, cloudCannotPlay: false)
        #expect(display.range == 0.5...2)
        #expect(display.footnotes.isEmpty)
    }

    /// The snapshot is a stream: a hand-off to an on-device voice that reaches 1.8× changes
    /// the range of a popover that is open; a stored 2× sits at the end and still reads 2×.
    @Test func aNewVoiceInTheSnapshotChangesTheRange() {
        let cloud = PlayerSpeedDisplay(support: .full, state: .playing, cloudCannotPlay: false)
        let local = PlayerSpeedDisplay(support: .onDevice(maximumRate: 1.8), state: .onDeviceVoice, cloudCannotPlay: false)
        #expect(cloud.range == 0.5...2)
        #expect(local.range == 0.5...1.8)
        #expect(cloud != local)
        #expect(local.sliderValue(2) == 1.8)
        #expect(cloud.sliderValue(2) == 2)
        #expect(PlayerSpeedStep.stepped(2, up: false, in: local.range) == 1.8)
        #expect(PlayerSpeedStep.stepped(1.8, up: false, in: local.range) == 1.75)
    }

    @Test(arguments: [PlayState.playing, .loading, .waitingForNetwork, .onDeviceVoice])
    func playingShowsWhenTheNewSpeedStarts(state: PlayState) {
        let display = PlayerSpeedDisplay(support: .full, state: state, cloudCannotPlay: false)
        #expect(display.footnotes == [.startsAfterSentence])
    }

    @Test(arguments: [PlayState.paused, .idle, .ended])
    func notPlayingHasNoTimingNote(state: PlayState) {
        #expect(PlayerSpeedDisplay(support: .full, state: state, cloudCannotPlay: false).footnotes.isEmpty)
    }

    /// C8: the offline note only while the cloud can't play.
    @Test func theOfflineNoteShowsOnlyWhileTheCloudCantPlay() {
        let offline = PlayerSpeedDisplay(support: .fixed, state: .playing, cloudCannotPlay: true)
        #expect(offline.footnotes == [.fixedSpeed, .startsAfterSentence, .offlineDownloads])
        let online = PlayerSpeedDisplay(support: .fixed, state: .playing, cloudCannotPlay: false)
        #expect(!online.footnotes.contains(.offlineDownloads))
    }

    @Test func spokenRateNamesNormalSpeed() {
        #expect(PlayerFormat.spokenRate(1) == String(localized: "Normal Speed"))
        #expect(PlayerFormat.spokenRate(1.35) != PlayerFormat.spokenRate(1))
        #expect(PlayerFormat.spokenRate(1.35).contains(1.35.formatted(.number.precision(.fractionLength(0...2)))))
    }
}
