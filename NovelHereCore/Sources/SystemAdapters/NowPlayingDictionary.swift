import Foundation
import ListeningCoordinator
import MediaPlayer

/// `NowPlayingInfo` as `MPNowPlayingInfoCenter.nowPlayingInfo` takes it (PLAN 6.9), without
/// the artwork, which only the iOS adapter loads.
///
/// The lock screen shows the title large and the artist and album below it, so the chapter
/// is the title and the book the album, and the artist line is a fake lyric (decision 75):
/// the sentence read aloud, or where play resumes, and nothing else (owner: "we only want
/// the sentence itself"). While the sentence's text is unknown or Show Sentence as Lyrics
/// is off (the coordinator then gives no sentence), it is the book's title and its author
/// (owner: "if there's no sentence, put book name + author"). Now Playing names no voice.
/// Times are audio seconds at 1x; the system extrapolates the elapsed time with the rate,
/// which the coordinator sets to 0 unless audio is heard.
///
/// No chapter number or chapter count (requests-10, decision 67): with a chapter count over
/// 1, MediaRemote turns CarPlay's steering-wheel next / previous ("in context" commands)
/// into next / previous chapter commands, which `MPRemoteCommandCenter` has no public
/// handler for, so every press was rejected before reaching the app (the owner's drive,
/// 2026-12-01: 21 of 21). Without it they arrive as next / previous track, which NovelHere
/// handles with the buttons' Go Back / Go Forward step (decision 59).
enum NowPlayingDictionary {
    /// Between the book's title and its author on the artist line.
    static let artistSeparator = " · "

    static func make(_ info: NowPlayingInfo) -> [String: Any] {
        var values: [String: Any] = [
            // Decision 75: the book's title for an untitled chapter, as the players show it.
            MPMediaItemPropertyTitle: info.chapterTitle.isEmpty ? info.bookTitle : info.chapterTitle,
            MPMediaItemPropertyAlbumTitle: info.bookTitle,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: info.elapsedSeconds,
            MPNowPlayingInfoPropertyPlaybackRate: info.rate,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let sentence = info.sentence, !sentence.isEmpty {
            values[MPMediaItemPropertyArtist] = sentence
        } else {
            let artist = [info.bookTitle, info.author].compactMap { $0?.isEmpty == false ? $0 : nil }
            if !artist.isEmpty { values[MPMediaItemPropertyArtist] = artist.joined(separator: artistSeparator) }
        }
        if let duration = info.durationSeconds { values[MPMediaItemPropertyPlaybackDuration] = duration }
        return values
    }

    /// Buffering shows as playing: the listener asked for audio and the button offers a
    /// pause; the elapsed time stands still at rate 0.
    static func playbackState(_ state: NowPlayingState) -> MPNowPlayingPlaybackState {
        switch state {
        case .playing, .buffering: .playing
        case .paused: .paused
        case .stopped: .stopped
        }
    }
}
