import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import SwiftUI
import Testing
@testable import HereBook

/// What the speed popover shows for the voice in use (design-2 §1.1, §1.10, C8).
struct SpeedSupportDisplayTests {
    /// A Fixed Speed voice (requests-6 decision 49: its own speed means nothing): the
    /// slider is off at 1×, with the note.
    @Test func fixedSpeedIsOffAtOneWithTheNote() {
        let display = PlayerSpeedDisplay(support: .fixed, state: .paused, cloudCannotPlay: false)
        #expect(display.isFixed)
        #expect(display.range == PlaybackRate.range)
        #expect(display.sliderValue(1.5) == 1)
        #expect(display.footnotes == [.fixedSpeed])
        #expect(!PlayerSpeedDisplay(support: .full, state: .paused, cloudCannotPlay: false).isFixed)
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

    /// requests-6 decision 50: while audible, letting go restarts the current sentence.
    @Test(arguments: [PlayState.playing, .loading, .waitingForNetwork, .onDeviceVoice])
    func playingSaysTheSentenceStartsAgain(state: PlayState) {
        let display = PlayerSpeedDisplay(support: .full, state: state, cloudCannotPlay: false)
        #expect(display.footnotes == [.restartsSentence])
    }

    @Test func theFootnotesWords() {
        #expect(PlayerSpeedDisplay.Footnote.restartsSentence.text
            == "When you let go, the current sentence starts again at the new speed.")
        #expect(PlayerSpeedDisplay.Footnote.offlineDownloads.text
            == "Offline, downloads and buffered audio play at the speed they were made.")
    }

    /// The clear question is asked only for a cloud voice whose speed changed while a book
    /// is open (the on-device voice keeps nothing).
    @Test func theClearQuestionIsOnlyForACloudVoiceWhoseSpeedChanged() {
        let cloud = SpeedVoice.cloud(configID: "a")
        #expect(PlayerSpeedButton.clearQuestionScope(voice: cloud, rateAtOpen: 1, committed: 1.5, bookID: "b")
            == PlayerSpeedButton.ClearQuestion(bookID: "b", configID: "a", newSpeed: 1.5, bytes: 0))
        #expect(PlayerSpeedButton.clearQuestionScope(voice: cloud, rateAtOpen: 1.5, committed: 1.5, bookID: "b") == nil)
        #expect(PlayerSpeedButton.clearQuestionScope(voice: .onDevice, rateAtOpen: 1, committed: 1.5, bookID: "b") == nil)
        #expect(PlayerSpeedButton.clearQuestionScope(voice: cloud, rateAtOpen: 1, committed: 1.5, bookID: nil) == nil)
        #expect(PlayerSpeedButton.clearQuestionScope(voice: nil, rateAtOpen: 1, committed: 1.5, bookID: "b") == nil)
    }

    /// The editor remembers the voice it opened on: its commits set that voice's speed.
    @Test @MainActor func theEditorCommitsForTheVoiceItOpenedOn() {
        var commits: [(Double, SpeedVoice?)] = []
        let editor = PlayerSpeedEditor(rate: 1) { rate, voice in commits.append((rate, voice)) }
        editor.opened(voice: .cloud(configID: "a"), rate: 1.25)
        #expect(editor.voice == .cloud(configID: "a"))
        #expect(editor.pump.shown == 1.25)
        editor.normal()
        #expect(commits.count == 1 && commits[0].0 == 1 && commits[0].1 == .cloud(configID: "a"))
        let closed = editor.closed()
        #expect(closed?.rateAtOpen == 1.25 && closed?.committed == 1 && closed?.voice == .cloud(configID: "a"))
        #expect(editor.closed() == nil)
    }

    @Test(arguments: [PlayState.paused, .idle, .ended])
    func notPlayingHasNoTimingNote(state: PlayState) {
        #expect(PlayerSpeedDisplay(support: .full, state: state, cloudCannotPlay: false).footnotes.isEmpty)
    }

    /// C8: the offline note only while the cloud can't play.
    @Test func theOfflineNoteShowsOnlyWhileTheCloudCantPlay() {
        let offline = PlayerSpeedDisplay(support: .fixed, state: .playing, cloudCannotPlay: true)
        #expect(offline.footnotes == [.fixedSpeed, .offlineDownloads])
        let online = PlayerSpeedDisplay(support: .fixed, state: .playing, cloudCannotPlay: false)
        #expect(!online.footnotes.contains(.offlineDownloads))
    }

    @Test func spokenRateNamesNormalSpeed() {
        #expect(PlayerFormat.spokenRate(1) == String(localized: "Normal Speed"))
        #expect(PlayerFormat.spokenRate(1.35) != PlayerFormat.spokenRate(1))
        #expect(PlayerFormat.spokenRate(1.35).contains(1.35.formatted(.number.precision(.fractionLength(0...2)))))
    }
}
