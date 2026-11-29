import Foundation
import ListeningCoordinator
import MediaPlayer

/// `NowPlayingInfo` as `MPNowPlayingInfoCenter.nowPlayingInfo` takes it (PLAN 6.9), without
/// the artwork, which only the iOS adapter loads.
///
/// The lock screen shows the title large and the artist and album below it, so the chapter
/// is the title, the author the artist and the book the album, as audiobook players lay it
/// out. While the on-device voice speaks, the artist line says so after the author (PLAN
/// 6.7 hand-off step 5), so a listener with the phone locked is told the voice changed.
/// Times are audio seconds at 1x; the system extrapolates the elapsed time with the rate,
/// which the coordinator sets to 0 unless audio is heard.
enum NowPlayingDictionary {
    /// Between the author and the on-device voice's label on the artist line.
    static let artistSeparator = " · "

    /// - Parameter onDeviceVoiceLabel: the app's words for the on-device voice, shown while
    ///   `info.isOnDeviceVoice`; nil shows nothing.
    static func make(_ info: NowPlayingInfo, onDeviceVoiceLabel: String? = nil) -> [String: Any] {
        var values: [String: Any] = [
            MPMediaItemPropertyTitle: info.chapterTitle,
            MPMediaItemPropertyAlbumTitle: info.bookTitle,
            MPNowPlayingInfoPropertyChapterNumber: info.chapterIndex,
            MPNowPlayingInfoPropertyChapterCount: info.chapterCount,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: info.elapsedSeconds,
            MPNowPlayingInfoPropertyPlaybackRate: info.rate,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        let voice = info.isOnDeviceVoice ? onDeviceVoiceLabel : nil
        let artist = [info.author, voice].compactMap { $0?.isEmpty == false ? $0 : nil }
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
