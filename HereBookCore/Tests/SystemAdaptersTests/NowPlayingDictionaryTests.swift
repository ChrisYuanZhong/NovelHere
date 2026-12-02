import Foundation
import ListeningCoordinator
import MediaPlayer
import Testing
@testable import SystemAdapters

/// What the lock screen is given (PLAN 6.9).
@Suite struct NowPlayingDictionaryTests {
    static let info = NowPlayingInfo(
        bookID: "book", bookTitle: "故乡", author: "鲁迅", chapterTitle: "第一章", sentence: "我冒了严寒，回到相隔二千余里的故乡去。",
        chapterIndex: 2, chapterCount: 6, elapsedSeconds: 12.5, durationSeconds: 300, rate: 1.5, state: .playing)

    /// Decision 70: the sentence is the artist line, a fake lyric under the chapter.
    @Test func theChapterIsTheTitleTheSentenceTheArtistAndTheBookTheAlbum() {
        let values = NowPlayingDictionary.make(Self.info)
        #expect(values[MPMediaItemPropertyTitle] as? String == "第一章")
        #expect(values[MPMediaItemPropertyArtist] as? String == "我冒了严寒，回到相隔二千余里的故乡去。")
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

    /// While the sentence's text is unknown the author stands in for it.
    @Test func theAuthorShowsWhileTheSentenceIsUnknown() {
        var info = Self.info
        info.sentence = nil
        #expect(NowPlayingDictionary.make(info)[MPMediaItemPropertyArtist] as? String == "鲁迅")
        info.sentence = ""
        #expect(NowPlayingDictionary.make(info)[MPMediaItemPropertyArtist] as? String == "鲁迅")
    }

    @Test func whatIsUnknownIsLeftOut() {
        var info = Self.info
        info.author = nil
        info.sentence = nil
        info.durationSeconds = nil
        let values = NowPlayingDictionary.make(info)
        #expect(values[MPMediaItemPropertyArtist] == nil)
        #expect(values[MPMediaItemPropertyPlaybackDuration] == nil)
    }

    /// PLAN 6.7 hand-off step 5: Now Playing says that the on-device voice speaks, on the
    /// artist line before the sentence (decision 75: a long sentence would push it out of
    /// sight after it), in the app's words.
    @Test func theOnDeviceVoiceIsNamedBeforeTheSentence() {
        var info = Self.info
        info.isOnDeviceVoice = true
        let values = NowPlayingDictionary.make(info, onDeviceVoiceLabel: "本地语音")
        #expect(values[MPMediaItemPropertyArtist] as? String == "本地语音 · 我冒了严寒，回到相隔二千余里的故乡去。")
        #expect(values[MPMediaItemPropertyTitle] as? String == "第一章")
        #expect(values[MPMediaItemPropertyAlbumTitle] as? String == "故乡")

        info.sentence = nil
        #expect(NowPlayingDictionary.make(info, onDeviceVoiceLabel: "本地语音")[MPMediaItemPropertyArtist] as? String == "本地语音 · 鲁迅")
        info.author = nil
        #expect(NowPlayingDictionary.make(info, onDeviceVoiceLabel: "本地语音")[MPMediaItemPropertyArtist] as? String == "本地语音")
    }

    @Test func aCloudVoiceShowsTheSentenceAlone() {
        var info = Self.info
        info.isOnDeviceVoice = false
        let values = NowPlayingDictionary.make(info, onDeviceVoiceLabel: "本地语音")
        #expect(values[MPMediaItemPropertyArtist] as? String == "我冒了严寒，回到相隔二千余里的故乡去。")
        // Without a label nothing is added.
        info.isOnDeviceVoice = true
        #expect(NowPlayingDictionary.make(info)[MPMediaItemPropertyArtist] as? String == "我冒了严寒，回到相隔二千余里的故乡去。")
    }

    @Test func bufferingShowsAsPlaying() {
        #expect(NowPlayingDictionary.playbackState(.playing) == .playing)
        #expect(NowPlayingDictionary.playbackState(.buffering) == .playing)
        #expect(NowPlayingDictionary.playbackState(.paused) == .paused)
        #expect(NowPlayingDictionary.playbackState(.stopped) == .stopped)
    }
}
