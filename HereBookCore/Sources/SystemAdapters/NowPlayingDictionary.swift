import Foundation
import ListeningCoordinator
import MediaPlayer

/// `NowPlayingInfo` as `MPNowPlayingInfoCenter.nowPlayingInfo` takes it (PLAN 6.9), without
/// the artwork, which only the iOS adapter loads.
///
/// The lock screen shows the title large and the artist and album below it, so the chapter
/// is the title and the book the album, and the artist line is a fake lyric (decision 75):
/// the sentence read aloud, or where play resumes, in place of the author, who shows only
/// while the sentence's text is unknown or Show Sentence as Lyrics is off (the coordinator
/// then gives no sentence). While the on-device voice speaks, the artist line
/// says so before the sentence (PLAN 6.7 hand-off step 5), where a long sentence cannot
/// push it out of sight, so a listener with the phone locked is told the voice changed.
/// Times are audio seconds at 1x; the system extrapolates the elapsed time with the rate,
/// which the coordinator sets to 0 unless audio is heard.
///
/// No chapter number or chapter count (requests-10, decision 67): with a chapter count over
/// 1, MediaRemote turns CarPlay's steering-wheel next / previous ("in context" commands)
/// into next / previous chapter commands, which `MPRemoteCommandCenter` has no public
/// handler for, so every press was rejected before reaching the app (the owner's drive,
/// 2026-12-01: 21 of 21). Without it they arrive as next / previous track, which HereBook
/// handles with the buttons' Go Back / Go Forward step (decision 59).
enum NowPlayingDictionary {
    /// Between the on-device voice's label and the sentence on the artist line.
    static let artistSeparator = " · "

    /// - Parameter onDeviceVoiceLabel: the app's words for the on-device voice, shown while
    ///   `info.isOnDeviceVoice`; nil shows nothing.
    static func make(_ info: NowPlayingInfo, onDeviceVoiceLabel: String? = nil) -> [String: Any] {
        var values: [String: Any] = [
            MPMediaItemPropertyTitle: info.chapterTitle,
            MPMediaItemPropertyAlbumTitle: info.bookTitle,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: info.elapsedSeconds,
            MPNowPlayingInfoPropertyPlaybackRate: info.rate,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        let voice = info.isOnDeviceVoice ? onDeviceVoiceLabel : nil
        let line = info.sentence?.isEmpty == false ? info.sentence : info.author
        let artist = [voice, line].compactMap { $0?.isEmpty == false ? $0 : nil }
        if !artist.isEmpty { values[MPMediaItemPropertyArtist] = artist.joined(separator: artistSeparator) }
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
