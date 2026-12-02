import Foundation
import ListeningCoordinator
import MediaPlayer
import Testing
@testable import SystemAdapters

/// What the lock screen is given (PLAN 6.9).
@Suite struct NowPlayingDictionaryTests {
    static let info = NowPlayingInfo(
        bookID: "book", bookTitle: "故乡", author: "鲁迅", chapterTitle: "第一章", chapterIndex: 2, chapterCount: 6,
        elapsedSeconds: 12.5, durationSeconds: 300, rate: 1.5, state: .playing)

    @Test func theChapterIsTheTitleTheAuthorTheArtistAndTheBookTheAlbum() {
        let values = NowPlayingDictionary.make(Self.info)
        #expect(values[MPMediaItemPropertyTitle] as? String == "第一章")
        #expect(values[MPMediaItemPropertyArtist] as? String == "鲁迅")
        #expect(values[MPMediaItemPropertyAlbumTitle] as? String == "故乡")
        #expect(values[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 12.5)
        #expect(values[MPMediaItemPropertyPlaybackDuration] as? Double == 300)
        #expect(values[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1.5)
        #expect(values[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1)
        #expect(values[MPNowPlayingInfoPropertyMediaType] as? UInt == MPNowPlayingInfoMediaType.audio.rawValue)
    }

    /// Decision 67: no chapter count or number, so CarPlay's steering-wheel next / previous
    /// arrive as track commands, which the app handles, not as chapter commands, which it
    /// cannot receive.
    @Test func noChapterCountSoCarButtonsArriveAsTrackCommands() {
        let values = NowPlayingDictionary.make(Self.info)
        #expect(values[MPNowPlayingInfoPropertyChapterCount] == nil)
        #expect(values[MPNowPlayingInfoPropertyChapterNumber] == nil)
    }

    @Test func whatIsUnknownIsLeftOut() {
        var info = Self.info
        info.author = nil
        info.durationSeconds = nil
        let values = NowPlayingDictionary.make(info)
        #expect(values[MPMediaItemPropertyArtist] == nil)
        #expect(values[MPMediaItemPropertyPlaybackDuration] == nil)
    }

    /// PLAN 6.7 hand-off step 5: Now Playing says that the on-device voice speaks, on the
    /// artist line after the author, in the app's words.
    @Test func theOnDeviceVoiceIsNamedAfterTheAuthor() {
        var info = Self.info
        info.isOnDeviceVoice = true
        let values = NowPlayingDictionary.make(info, onDeviceVoiceLabel: "本地语音")
        #expect(values[MPMediaItemPropertyArtist] as? String == "鲁迅 · 本地语音")
        #expect(values[MPMediaItemPropertyTitle] as? String == "第一章")
        #expect(values[MPMediaItemPropertyAlbumTitle] as? String == "故乡")

        info.author = nil
        #expect(NowPlayingDictionary.make(info, onDeviceVoiceLabel: "本地语音")[MPMediaItemPropertyArtist] as? String == "本地语音")
    }

    @Test func aCloudVoiceShowsTheAuthorAlone() {
        var info = Self.info
        info.isOnDeviceVoice = false
        let values = NowPlayingDictionary.make(info, onDeviceVoiceLabel: "本地语音")
        #expect(values[MPMediaItemPropertyArtist] as? String == "鲁迅")
        // Without a label nothing is added.
        info.isOnDeviceVoice = true
        #expect(NowPlayingDictionary.make(info)[MPMediaItemPropertyArtist] as? String == "鲁迅")
    }

    @Test func bufferingShowsAsPlaying() {
        #expect(NowPlayingDictionary.playbackState(.playing) == .playing)
        #expect(NowPlayingDictionary.playbackState(.buffering) == .playing)
        #expect(NowPlayingDictionary.playbackState(.paused) == .paused)
        #expect(NowPlayingDictionary.playbackState(.stopped) == .stopped)
    }
}
