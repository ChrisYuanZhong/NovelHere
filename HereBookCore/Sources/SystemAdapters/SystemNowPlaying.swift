#if os(iOS)
import ListeningCoordinator
import MediaPlayer
import UIKit

/// `MPNowPlayingInfoCenter` as `NowPlayingPublishing` (PLAN 6.9): title, chapter, author,
/// the book's cover, elapsed time, duration, rate and playback state, and while the
/// on-device voice speaks the app's label for it (`NowPlayingDictionary`). The cover is
/// loaded once per book and kept while that book is published.
@MainActor
public final class SystemNowPlaying: NowPlayingPublishing {
    private let center: MPNowPlayingInfoCenter
    private let onDeviceVoiceLabel: String?
    private var cover: (url: URL, artwork: MPMediaItemArtwork?)?

    /// - Parameter onDeviceVoiceLabel: the app's localised words for the on-device voice.
    public init(onDeviceVoiceLabel: String? = nil) {
        center = .default()
        self.onDeviceVoiceLabel = onDeviceVoiceLabel
    }

    public func publish(_ info: NowPlayingInfo) async {
        var values = NowPlayingDictionary.make(info, onDeviceVoiceLabel: onDeviceVoiceLabel)
        if let artwork = artwork(for: info.coverImageURL) { values[MPMediaItemPropertyArtwork] = artwork }
        center.nowPlayingInfo = values
        center.playbackState = NowPlayingDictionary.playbackState(info.state)
    }

    public func clear() async {
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
        cover = nil
    }

    private func artwork(for url: URL?) -> MPMediaItemArtwork? {
        guard let url else {
            cover = nil
            return nil
        }
        if let cover, cover.url == url { return cover.artwork }
        let artwork = Self.loadArtwork(url)
        cover = (url, artwork)
        return artwork
    }

    /// Nonisolated, so the request handler is too: MediaPlayer calls it on a queue of its own.
    private nonisolated static func loadArtwork(_ url: URL) -> MPMediaItemArtwork? {
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
#endif
