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

    /// Decision 75: the sentence is the artist line, a fake lyric under the chapter.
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

    /// Decision 75: with no sentence (its text unknown, or Show Sentence as Lyrics off) the
    /// artist line is the book's title and its author (owner: "if there's no sentence, put
    /// book name + author").
    @Test func withoutASentenceTheBookAndItsAuthorShow() {
        var info = Self.info
        info.sentence = nil
        #expect(NowPlayingDictionary.make(info)[MPMediaItemPropertyArtist] as? String == "故乡 · 鲁迅")
        info.sentence = ""
        #expect(NowPlayingDictionary.make(info)[MPMediaItemPropertyArtist] as? String == "故乡 · 鲁迅")
        info.author = nil
        #expect(NowPlayingDictionary.make(info)[MPMediaItemPropertyArtist] as? String == "故乡")
        info.author = ""
        #expect(NowPlayingDictionary.make(info)[MPMediaItemPropertyArtist] as? String == "故乡")
    }

    /// Decision 75: an untitled chapter shows the book's title as the main line.
    @Test func anUntitledChapterShowsTheBooksTitle() {
        var info = Self.info
        info.chapterTitle = ""
        #expect(NowPlayingDictionary.make(info)[MPMediaItemPropertyTitle] as? String == "故乡")
        info.sentence = nil
        #expect(NowPlayingDictionary.make(info)[MPMediaItemPropertyTitle] as? String == "故乡")
    }

    @Test func whatIsUnknownIsLeftOut() {
        var info = Self.info
        info.bookTitle = ""
        info.author = nil
        info.sentence = nil
        info.durationSeconds = nil
        let values = NowPlayingDictionary.make(info)
        #expect(values[MPMediaItemPropertyArtist] == nil)
        #expect(values[MPMediaItemPropertyPlaybackDuration] == nil)
    }

    /// Decision 75: Now Playing names no voice; the artist line is the sentence itself, or
    /// the book and its author, whatever voice reads (owner: "we only want the sentence
    /// itself").
    @Test func noVoiceIsNamed() {
        var info = Self.info
        for isOnDeviceVoice in [false, true] {
            info.isOnDeviceVoice = isOnDeviceVoice
            info.sentence = Self.info.sentence
            #expect(NowPlayingDictionary.make(info)[MPMediaItemPropertyArtist] as? String == "我冒了严寒，回到相隔二千余里的故乡去。")
            info.sentence = nil
            #expect(NowPlayingDictionary.make(info)[MPMediaItemPropertyArtist] as? String == "故乡 · 鲁迅")
        }
    }

    @Test func bufferingShowsAsPlaying() {
        #expect(NowPlayingDictionary.playbackState(.playing) == .playing)
        #expect(NowPlayingDictionary.playbackState(.buffering) == .playing)
        #expect(NowPlayingDictionary.playbackState(.paused) == .paused)
        #expect(NowPlayingDictionary.playbackState(.stopped) == .stopped)
    }
}
