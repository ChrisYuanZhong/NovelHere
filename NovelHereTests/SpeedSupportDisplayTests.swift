import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import SwiftUI
import Testing
@testable import NovelHere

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

    /// A closed session with the voice "a", opened at 1×.
    private static func session(
        _ voice: SpeedVoice? = .cloud(configID: "a"), committed: Double, tried: Set<Double>
    ) -> PlayerSpeedEditor.ClosedSession {
        PlayerSpeedEditor.ClosedSession(
            voice: voice, rateAtOpen: 1, committed: committed, tried: tried, openedAt: Date(timeIntervalSince1970: 100))
    }

    /// The clear question is asked only for a cloud voice whose speed changed while a book
    /// is open (the on-device voice keeps nothing).
    @Test func theClearQuestionIsOnlyForACloudVoiceWhoseSpeedChanged() {
        #expect(PlayerSpeedButton.closeAction(after: Self.session(committed: 1.5, tried: [1.5]), bookID: "b")
            == .ask(PlayerSpeedButton.ClearQuestion(bookID: "b", configID: "a", newSpeed: 1.5, bytes: 0)))
        #expect(PlayerSpeedButton.closeAction(after: Self.session(committed: 1, tried: []), bookID: "b") == nil)
        #expect(PlayerSpeedButton.closeAction(after: Self.session(.onDevice, committed: 1.5, tried: [1.5]), bookID: "b") == nil)
        #expect(PlayerSpeedButton.closeAction(after: Self.session(committed: 1.5, tried: [1.5]), bookID: nil) == nil)
        #expect(PlayerSpeedButton.closeAction(after: Self.session(nil, committed: 1.5, tried: [1.5]), bookID: "b") == nil)
    }

    /// Decision 57: back at the speed it opened with after trying others, the tried speeds'
    /// audio bought since the popover opened is cleared without a question; 1.0 → 1.5 →
    /// 1.2 asks (the question covers 1.0 and 1.5).
    @Test func backAtTheOpeningSpeedClearsTheTriedSpeedsUnasked() {
        let opened = Date(timeIntervalSince1970: 100)
        #expect(PlayerSpeedButton.closeAction(after: Self.session(committed: 1, tried: [1.5, 1]), bookID: "b")
            == .clearTried(PlayerSpeedButton.TriedSpeeds(
                bookID: "b", configID: "a", speeds: [1.5], currentSpeed: 1, since: opened)))
        #expect(PlayerSpeedButton.closeAction(after: Self.session(committed: 1.2, tried: [1.5, 1.2]), bookID: "b")
            == .ask(PlayerSpeedButton.ClearQuestion(bookID: "b", configID: "a", newSpeed: 1.2, bytes: 0)))
        #expect(PlayerSpeedButton.closeAction(after: Self.session(.onDevice, committed: 1, tried: [1.5, 1]), bookID: "b") == nil)
    }

    /// The editor remembers the voice it opened on: its commits set that voice's speed.
    @Test @MainActor func theEditorCommitsForTheVoiceItOpenedOn() {
        var commits: [(Double, SpeedVoice?)] = []
        let editor = PlayerSpeedEditor(rate: 1) { rate, voice in commits.append((rate, voice)) }
        editor.opened(voice: .cloud(configID: "a"), rate: 1.25, support: .full)
        #expect(editor.voice == .cloud(configID: "a"))
        #expect(editor.pump.shown == 1.25)
        editor.normal()
        #expect(commits.count == 1 && commits[0].0 == 1 && commits[0].1 == .cloud(configID: "a"))
        let closed = editor.closed()
        #expect(closed?.rateAtOpen == 1.25 && closed?.committed == 1 && closed?.voice == .cloud(configID: "a"))
        #expect(editor.closed() == nil)
    }

    /// Decision 57: a session records every speed committed while it is open, from its
    /// opening on, and when it opened.
    @Test @MainActor func aSessionRecordsTheSpeedsTriedInIt() throws {
        let editor = PlayerSpeedEditor(rate: 1) { _, _ in }
        editor.pump.commitNow(1.25)
        let opened = Date(timeIntervalSince1970: 500)
        editor.opened(voice: .cloud(configID: "a"), rate: 1, support: .full, at: opened)
        editor.beginDrag()
        editor.drag(1.5, in: PlaybackRate.range)
        editor.endDrag()
        editor.beginDrag()
        editor.drag(1, in: PlaybackRate.range)
        editor.endDrag()
        let closed = try #require(editor.closed())
        #expect(closed.tried == [1.5, 1])
        #expect(closed.committed == 1 && closed.rateAtOpen == 1)
        #expect(closed.openedAt == opened)
        // The next session starts with nothing tried.
        editor.opened(voice: .cloud(configID: "a"), rate: 1, support: .full)
        #expect(editor.closed()?.tried == [])
    }

    /// app-ui-3: while the popover is open, a switch of the voice playing (a failover, Siri)
    /// leaves the slider on the speed of the voice it opened on, which its header names and
    /// its commits set; once closed, the button follows the voice in use again.
    @Test @MainActor func anOpenPopoverKeepsItsVoicesSpeedThroughAVoiceSwitch() {
        let editor = PlayerSpeedEditor(rate: 1.2) { _, _ in }
        let xiaoxiao = SpeedVoice.cloud(configID: "xiaoxiao")
        let yunxi = SpeedVoice.cloud(configID: "yunxi")
        let speeds = VoiceSpeeds(cloud: ["xiaoxiao": 1.2, "yunxi": 1])
        editor.opened(voice: xiaoxiao, rate: 1.2, support: .full)
        editor.follow(NowPlayingParts.Speed(rate: 1, voice: yunxi, speeds: speeds))
        #expect(editor.pump.shown == 1.2)
        editor.follow(NowPlayingParts.Speed(rate: 1.3, voice: xiaoxiao, speeds: speeds))
        #expect(editor.pump.shown == 1.3)
        _ = editor.closed()
        editor.follow(NowPlayingParts.Speed(rate: 1, voice: yunxi, speeds: speeds))
        #expect(editor.pump.shown == 1)
    }

    /// An open popover sets the speed of the voice it opened on: while another voice plays
    /// (a failover from an OpenAI-compatible voice to an Azure one), the slider keeps the
    /// range of the voice it opened on, as it was then; while that voice plays, or once the
    /// popover is closed, the range of the voice in use.
    @Test @MainActor func anOpenPopoverKeepsItsVoicesRangeThroughAVoiceSwitch() {
        let editor = PlayerSpeedEditor(rate: 3) { _, _ in }
        let server = SpeedVoice.cloud(configID: "server")
        let azure = SpeedVoice.cloud(configID: "azure")
        let speeds = VoiceSpeeds(cloud: ["server": 3, "azure": 1], ranges: ["server": 0.25...4])
        let wide = SpeedSupport.adjustable(0.25...4)
        let onServer = NowPlayingParts.Speed(rate: 3, voice: server, speeds: speeds, support: wide)
        let onAzure = NowPlayingParts.Speed(rate: 1, voice: azure, speeds: speeds, support: .full)
        editor.opened(voice: server, rate: 3, support: wide)
        #expect(editor.support(during: onServer) == wide)
        #expect(editor.support(during: onAzure) == wide)
        let display = PlayerSpeedDisplay(support: editor.support(during: onAzure), state: .playing, cloudCannotPlay: false)
        #expect(display.range == 0.25...4)
        #expect(display.sliderValue(3) == 3)
        // The voice it opened on plays again: its support as it is now (an edit may change it).
        let fixedNow = NowPlayingParts.Speed(rate: 3, voice: server, speeds: speeds, support: .fixed)
        #expect(editor.support(during: fixedNow) == .fixed)
        _ = editor.closed()
        #expect(editor.support(during: onAzure) == .full)
        // The reverse: opened on an Azure voice, a commit never reaches past 2x.
        editor.opened(voice: azure, rate: 1, support: .full)
        #expect(editor.support(during: onServer) == .full)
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
        #expect(PlayerFormat.spokenRate(1, locale: Locale(identifier: "zh-Hans")) == "正常速度")
        #expect(PlayerFormat.spokenRate(1.2, locale: Locale(identifier: "zh-Hans")) == "1.2 倍速")
        #expect(PlayerFormat.spokenRate(1.35) != PlayerFormat.spokenRate(1))
        #expect(PlayerFormat.spokenRate(1.35).contains(1.35.formatted(.number.precision(.fractionLength(0...2)))))
    }
}
